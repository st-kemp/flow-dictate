/// Joins the cleaned pieces of a long dictation. Pieces are sentence-aligned chunks, so they are joined with a space:
/// a blank line between every chunk (v4) made staccato paragraphs. A paragraph break is kept only where a piece
/// itself starts or ends with a line break. PostPolish.paragraphize then decides the paragraph layout.
public enum ChunkJoin {
    public static func join(_ pieces: [String]) -> String {
        var out = ""
        for piece in pieces where !piece.isEmpty {
            if out.isEmpty { out = piece; continue }
            if out.hasSuffix("\n") || piece.hasPrefix("\n") {
                out += piece
            } else {
                out += " " + piece
            }
        }
        return out
    }
}
