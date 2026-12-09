import Foundation
import FlowCleanup
#if canImport(LlamaSwift) && !targetEnvironment(simulator)
import LlamaSwift
#endif

/// llama.cpp runner for the onboard cleanup model (main app only, never the keyboard extension).
///
/// - Metal (all layers on the GPU) while the app is in the foreground; CPU only (no GPU layers, no KQV/op offload) when
///   it is in the background, where iOS forbids GPU work. Switching reloads the model (mmap, about a second).
/// - Prefix KV cache: the prompt v4 system text and few-shot turns (about 1k tokens) are decoded once per load; each
///   dictation removes everything after the prefix (llama_memory_seq_rm) and decodes only its own turn.
/// - Greedy decoding, no repetition penalty, stops at <|im_end|> or the eval's token limit or the deadline.
actor LlamaRunner {
    static let shared = LlamaRunner()

    struct Output {
        let text: String
        let promptTokens: Int
        let outputTokens: Int
        let prefixTokens: Int
        let prefixWasCached: Bool
        let loadMs: Int
        let prefillMs: Int
        let generateMs: Int
        let backend: String
        let hitLimit: Bool
        let timedOut: Bool
    }

    enum RunnerError: LocalizedError {
        case notCompiled, loadFailed(String), contextFailed, tokenize, tooLong(Int), decode(Int32)
        var errorDescription: String? {
            switch self {
            case .notCompiled: return "llama.cpp isn't in this build (Simulator)"
            case .loadFailed(let p): return "couldn't load the model at " + p
            case .contextFailed: return "couldn't create the llama.cpp context"
            case .tokenize: return "tokenize failed"
            case .tooLong(let n): return "input too long (" + String(n) + " tokens)"
            case .decode(let c): return "decode failed (" + String(c) + ")"
            }
        }
    }

    static var isCompiledIn: Bool {
        #if canImport(LlamaSwift) && !targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    static let contextSize = 3072
    static let batchSize = 512

    /// What's loaded, for Diagnostics.
    private(set) var loadedDescription = "not loaded"
    private(set) var lastRunDescription = "none yet"

    func status() -> (loaded: String, lastRun: String) { (loadedDescription, lastRunDescription) }

    #if canImport(LlamaSwift) && !targetEnvironment(simulator)
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private var loadedPath: String?
    private var loadedGPU = false
    private var prefixCount = 0
    private static var backendReady = false

    /// Loads the model (if needed, or if the backend changed) and decodes the prompt prefix. Returns load milliseconds.
    @discardableResult
    func prepare(path: String, gpu: Bool) throws -> Int {
        if loadedPath == path, loadedGPU == gpu, ctx != nil, prefixCount > 0 { return 0 }
        let start = Date()
        unload()
        if !Self.backendReady { llama_backend_init(); Self.backendReady = true }
        var mparams = llama_model_default_params()
        mparams.n_gpu_layers = gpu ? 99 : 0
        guard let m = llama_model_load_from_file(path, mparams) else { throw RunnerError.loadFailed(path) }
        var cparams = llama_context_default_params()
        cparams.n_ctx = UInt32(Self.contextSize)
        cparams.n_batch = UInt32(Self.batchSize)
        cparams.n_ubatch = UInt32(Self.batchSize)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = Int32(max(2, min(gpu ? 4 : 6, cores - 2)))
        cparams.n_threads = threads
        cparams.n_threads_batch = threads
        cparams.flash_attn_type = gpu ? LLAMA_FLASH_ATTN_TYPE_AUTO : LLAMA_FLASH_ATTN_TYPE_DISABLED
        cparams.offload_kqv = gpu
        cparams.op_offload = gpu
        cparams.no_perf = true
        guard let c = llama_init_from_model(m, cparams) else {
            llama_model_free(m)
            throw RunnerError.contextFailed
        }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        sampler = chain
        loadedPath = path
        loadedGPU = gpu

        // Prefix cache: decode the static prompt once.
        var prefix = try tokenize(LLMPromptV5.chatMLPrefix, addSpecial: true)
        try decode(&prefix)
        prefixCount = prefix.count
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        loadedDescription = (path as NSString).lastPathComponent + " on " + (gpu ? "Metal" : "CPU") + ", prefix " + String(prefixCount) + " tokens cached, loaded in " + String(ms) + " ms"
        return ms
    }

    func generate(transcript: String, path: String, gpu: Bool, inputWords: Int, timeout: Double, grammar: String? = nil) throws -> Output {
        let wasCached = loadedPath == path && loadedGPU == gpu && ctx != nil && prefixCount > 0
        let loadMs = try prepare(path: path, gpu: gpu)
        // The clock starts here, after any wait for the actor (a warm-up load in progress) and the load itself: v4 started
        // it before the call, so the first dictation after a cold start timed out with zero tokens (Test Lab fill-001: 10.2 s).
        let deadline = Date().addingTimeInterval(timeout)
        guard let ctx, let vocab, let sampler else { throw RunnerError.contextFailed }
        // Drop the previous dictation's turn; the prefix stays in the KV cache.
        let memory = llama_get_memory(ctx)
        _ = llama_memory_seq_rm(memory, 0, llama_pos(prefixCount), -1)
        llama_sampler_reset(sampler)
        // Allowed-words grammar for this dictation: the model can only emit words from the transcript / rules output, so it
        // cannot invent words. It goes in front of the greedy sampler and is dropped again after this generation.
        var grammarOn = false
        if let grammar, llama_sampler_chain_n(sampler) == 1 {
            let g = grammar.withCString { gs in "root".withCString { rs in llama_sampler_init_grammar(vocab, gs, rs) } }
            if let g, let greedy = llama_sampler_chain_remove(sampler, 0) {
                llama_sampler_chain_add(sampler, g)
                llama_sampler_chain_add(sampler, greedy)
                grammarOn = true
            } else if let g {
                llama_sampler_free(g)
            }
        }
        defer {
            if grammarOn, llama_sampler_chain_n(sampler) == 2, let g = llama_sampler_chain_remove(sampler, 0) { llama_sampler_free(g) }
        }

        let prefillStart = Date()
        var turn = try tokenize(LLMPromptV5.chatMLSuffix(transcript: transcript), addSpecial: false)
        let room = Self.contextSize - prefixCount - turn.count
        guard room > 32 else { throw RunnerError.tooLong(turn.count) }
        let limit = min(LLMPromptV5.maxTokens(inputTokens: max(8, inputWords)), room - 1)
        try decode(&turn)
        let prefillMs = Int(Date().timeIntervalSince(prefillStart) * 1000)

        let genStart = Date()
        var bytes: [UInt8] = []
        var produced = 0
        var timedOut = false
        var hitLimit = false
        while true {
            if produced >= limit { hitLimit = true; break }
            if Date() > deadline { timedOut = true; break }
            if CleanupCancel.isRequested { timedOut = true; break }
            var token = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            bytes.append(contentsOf: piece(token))
            produced += 1
            let rc = llama_decode(ctx, llama_batch_get_one(&token, 1))
            if rc != 0 { throw RunnerError.decode(rc) }
        }
        let text = String(decoding: bytes, as: UTF8.self)
        let output = Output(text: text, promptTokens: prefixCount + turn.count, outputTokens: produced, prefixTokens: prefixCount,
                            prefixWasCached: wasCached, loadMs: loadMs, prefillMs: prefillMs,
                            generateMs: Int(Date().timeIntervalSince(genStart) * 1000), backend: gpu ? "metal" : "cpu",
                            hitLimit: hitLimit, timedOut: timedOut)
        lastRunDescription = String(output.outputTokens) + " tokens in " + String(output.generateMs) + " ms (prefill " + String(prefillMs) + " ms, " + output.backend + (wasCached ? ", prefix cached" : ", cold load " + String(loadMs) + " ms") + (timedOut ? ", TIMED OUT" : "") + ")"
        return output
    }

    func unload() {
        if let sampler { llama_sampler_free(sampler) }
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
        sampler = nil; ctx = nil; model = nil; vocab = nil
        loadedPath = nil; prefixCount = 0
        loadedDescription = "not loaded"
    }

    private func tokenize(_ text: String, addSpecial: Bool) throws -> [llama_token] {
        guard let vocab else { throw RunnerError.contextFailed }
        let utf8 = Array(text.utf8CString)
        let length = Int32(utf8.count - 1)
        var capacity = Int32(length) + 8
        var tokens = [llama_token](repeating: 0, count: Int(capacity))
        var n = utf8.withUnsafeBufferPointer { p in
            llama_tokenize(vocab, p.baseAddress, length, &tokens, capacity, addSpecial, true)
        }
        if n < 0 {
            capacity = -n
            tokens = [llama_token](repeating: 0, count: Int(capacity))
            n = utf8.withUnsafeBufferPointer { p in
                llama_tokenize(vocab, p.baseAddress, length, &tokens, capacity, addSpecial, true)
            }
        }
        guard n >= 0 else { throw RunnerError.tokenize }
        return Array(tokens.prefix(Int(n)))
    }

    private func decode(_ tokens: inout [llama_token]) throws {
        guard let ctx else { throw RunnerError.contextFailed }
        var offset = 0
        while offset < tokens.count {
            let n = min(Self.batchSize, tokens.count - offset)
            let rc = tokens.withUnsafeMutableBufferPointer { buf in
                llama_decode(ctx, llama_batch_get_one(buf.baseAddress! + offset, Int32(n)))
            }
            if rc != 0 { throw RunnerError.decode(rc) }
            offset += n
        }
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        guard let vocab else { return [] }
        var capacity: Int32 = 64
        var buf = [CChar](repeating: 0, count: Int(capacity))
        var n = llama_token_to_piece(vocab, token, &buf, capacity, 0, false)
        if n < 0 {
            capacity = -n
            buf = [CChar](repeating: 0, count: Int(capacity))
            n = llama_token_to_piece(vocab, token, &buf, capacity, 0, false)
        }
        guard n > 0 else { return [] }
        return buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
    }
    #else
    func prepare(path: String, gpu: Bool) throws -> Int { throw RunnerError.notCompiled }
    func generate(transcript: String, path: String, gpu: Bool, inputWords: Int, timeout: Double, grammar: String? = nil) throws -> Output {
        throw RunnerError.notCompiled
    }
    func unload() {}
    #endif
}
