# App Groups, free signing and the "opens the app every time" bug

## What the keyboard needs

The keyboard extension can't record, so it talks to the app. It needs to know one thing before it acts:
**is a dictation session alive in the app?** If yes, a tap starts recording in place. If no, it opens the app.

Before v3.1 the keyboard answered that question from a file/UserDefaults in an **App Group** only. If the App Group
doesn't work, the keyboard never sees the session, concludes "no session", and opens the app on every tap.

## What free signing does to App Groups (findings)

- **Sideloadly with a free Apple ID doesn't reliably grant the App Groups entitlement.** Reports from other sideloaded
  apps say "No App Group" is the usual symptom, and the fix is signing with AltStore / SideStore / Impactor instead.
  (e.g. kolbicz/WQFiles#33: "Sideloadly doesn't add the App Group"; gestaltx.wiki troubleshooting table.)
- **AltStore / SideStore rewrite the group id** per team (they append the team id) and list the real ids in an
  `ALTAppGroups` array in each bundle's Info.plist. An extension still asking for the original
  id gets nothing.
- **`UserDefaults(suiteName:)` hides the failure**: it returns a normal object even when the group
  isn't granted, but then each process has its own private copy. That is the likeliest cause of the bug:
  the app writes "session ready", the keyboard reads its own empty copy.
- `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` is the honest test: nil when the group
  isn't available to this process.
- Sideloadly may also rewrite the bundle id (the keyboard is always "<app bundle id>.keyboard"), so a hard-coded
  "group.com.stephenkemp.flowdictate" can stop matching.

Not verified on Stephen's phone: which of these applies to his Sideloadly install. The Diagnostics screens below answer it in
one look.

## What v3.1 does about it

1. **Group discovery at runtime** (Shared/SharedStore.swift, `SharedContainer`): tries the configured id, every
   group in embedded.mobileprovision, `ALTAppGroups`, and "group.<actual bundle id>", and uses the first one that has a
   real container. App and keyboard each resolve on their own, so they agree whenever the same group works for both.
2. **Shared state in files, not UserDefaults** (app.json, style.json in the container) with a heartbeat timestamp.
3. **Darwin ping/pong, no App Group needed.** The keyboard posts `ping`; a live app answers `pong.ready|recording|processing`
   (state is in the notification name). The keyboard trusts a shared-file heartbeat younger than 7 s, else a pong younger than 6 s,
   else it pings and waits 0.9 s, and only then opens the app. Notification names use a fixed prefix so signing can't change them.
4. **A tap in an active session never opens the app.** The old 1.5 s "app didn't answer, open it" fallback is gone: it now says
   "Session not responding, tap again".
5. **The session survives a dictation** and lasts for the chosen session length (8 min / 30 min / 1 h / until stopped, default 1 h).
6. **Without a group**: style travels as a Darwin notification (`style.<name>`) and a URL parameter; results travel on the
   clipboard with a private marker (needs Full Access) and are auto-inserted once.

## Where to look when something's wrong

- **App › Settings › Diagnostics** (or the home screen's Developer · Diagnostics) lists: bundle id, configured group, groups
  in the provisioning profile, group in use, shared write/read from the app, whether the keyboard's probe file is visible
  (and with the same group), session state, heartbeat age, audio engine, Darwin round trip to the keyboard, last auto-return result,
  last host app. **Copy report** / **Export report** put it in a text you can send.
- **Keyboard: long-press the status line** for its own panel (same checks from the keyboard side, Full Access, session state and
  how it knows, Darwin round trip in ms, bundle/group ids). Copy needs Full Access.

Reading the result:

| Diagnostics shows | Meaning |
|---|---|
| "App Group in use: none reachable" in both | No App Group at all: pure Darwin + clipboard mode. Works, but needs Full Access for results. |
| App and keyboard show different groups | Rewritten group ids; the discovery should agree, otherwise Darwin mode applies. |
| Group works, "Seen from keyboard: nothing yet" | Open the keyboard once and refresh. |
| Darwin round trip: no answer while a session runs | Notifications are blocked: the session can't be detected (report this). |

## Options if the group can't work

Install the IPA with AltStore or SideStore (they provision App Groups on a free account) or Impactor, or use a paid developer account.
Features that don't need the group work either way.
