# Local File Transfer

Transfer batches of 1–128 files between trusted Mac and Android devices over existing authenticated LAN or BLE sessions. Both peers must advertise file-transfer support. Ready LAN is preferred. A batch needs approval unless it qualifies for the recipient's automatic-receive setting.

## Sending

Android **Home** and Mac **Overview** show file-send controls after at least one device is trusted. On a new installation, add a device first.

On Mac, **Overview** and **Features → File transfer** accept drops; **Choose files** also opens the picker. Choose **Review** to check the selected files and recipient and then **Send files** to confirm. On Android, the picker review keeps the selection and recipient through rotation and lets you reconnect to the selected Mac. Both pickers reject selections over 128 files before sending. A Mac drop sends to the current compatible phone and pins that recipient.

The Mac picker confirmation is centered on the initiating display. The **Overview** File transfer heading keeps the same size through progress and results.

**Edge Drop** is on by default at the right edge. It can be moved to the left or top, or turned off in Settings → File transfer; an explicit choice is saved. It appears only for a current Finder file drag on the display containing the drag. Drops accept regular local files already available to Mac, up to 128 per batch. Folders, symbolic links, promised files, unavailable cloud files and mixed unsupported selections are rejected without partial sending. After the receiver verifies a drop, the shelf confirms the file count and recipient before dismissing. Edge Drop uses native drag observation and requires no Accessibility permission.

The Shelf edge selector stays at the trailing edge of its settings row. Its label and drag helper share the leading column; narrow layouts keep the selector trailing below them rather than squeezing or clipping text.

An accepted drop briefly names its target and follows its own preparation, approval, sending and verification state. Only receiver-verified completion shows **Sent**. Detailed progress remains in aniCe's existing transfer activity. Leaving the shelf does not cancel the transfer.

On Mac hardware that supports haptic feedback, the Edge Drop shelf and in-window target can give a light pulse when a drag enters or a drop is accepted. Edge Drop also gives feedback after verified completion. A pulse at drop time only means the target accepted the drop; check the transfer status for the result.

On Android, **Share → Send to Mac** sends one or more selected files to the connected compatible Mac. The send is pinned to that Mac. If disconnected, choose **Open aniCe** to connect, use Back to return to the original selection, then tap **Retry**. **Close** discards an unsent share. Text and link sharing keep their existing clipboard flow.

Mac sends prefer a ready LAN channel and request bounded setup when needed. If setup fails, the files remain pending with **Retry**, **Send over Bluetooth**, and **Cancel**; Bluetooth never starts silently. Android may use an already-capable BLE channel while LAN setup runs. A batch stays bound to its trusted peer.

With automatic LAN enabled, opening a new file picker or sending a new batch requests LAN even after a transport-level LAN Disconnect on either updated peer. A timed/indefinite connection Pause, disabled automation and the peer's native eligibility still take priority. Automatic receive and recovery of an existing batch do not manufacture a new user demand. Bluetooth fallback identifies its slower route and offers **Connect LAN for speed**; a capable LAN can upgrade the existing batch without reconnecting Bluetooth.

## Receiving and destinations

Receives default to `~/Downloads/aniCe` on Mac and `Downloads/aniCe` on Android. Each platform can remember a supported local folder and reset to its default. Android uses pending MediaStore entries for the default and a validated document-tree grant for a custom folder; cloud-only providers are unsupported.

Both platforms enable **Automatically receive files** by default for trusted senders; turning it off saves an explicit per-sender opt-out. On Mac, background transfer notifications default on with sound off by default. The receiver captures automatic consent and the destination when a complete offer arrives. If any file has an extension below, the recipient must approve the whole batch even with auto-receive on. Alerts say **Review required**, and the offer lists those files first.

**Files that need approval** (also in **Features → Send files** and the Guide): `.aab`, `.action`, `.apk`, `.apkm`, `.apks`, `.app`, `.appimage`, `.applescript`, `.bash`, `.bat`, `.cmd`, `.com`, `.command`, `.deb`, `.dmg`, `.exe`, `.hta`, `.inf`, `.jar`, `.js`, `.jse`, `.lnk`, `.mobileconfig`, `.mpkg`, `.msi`, `.pif`, `.pkg`, `.ps1`, `.reg`, `.rpm`, `.scpt`, `.scr`, `.sh`, `.terminal`, `.vbe`, `.vbs`, `.workflow`, `.wsf`, `.xapk`, `.zsh`.

The check is case-insensitive and uses filenames only. It does not inspect file contents or look inside archives. After approval, the app verifies and saves the files. Removing trust clears the sender's consent.

On Android Home, a pending manual offer appears below the connected device summary and before Quick access. The file list and destination stay visible above the equal-width **Accept** and **Decline** actions.

Android can automatically approve an incoming offer in the background when existing companion or approved transfer-service ownership permits it. Otherwise the offer stays pending until aniCe opens. An already-approved transfer can continue under its connected-device service without automatic Bluetooth setup; new automatic connection attempts still follow the Bluetooth/LAN preferences and native ownership rules.

Files are written to job-owned partials and published without overwriting existing files. Before publication, Android reads the saved partial back from MediaStore or the chosen folder provider and checks its size and SHA-256 against the sender's offer. A mismatch fails the transfer and removes the incomplete copy. Custom document providers are checked before use, but they do not guarantee atomic rename.

At the default Android destination, photos such as JPEGs keep their original bytes and are published with their image type so Android can index them for gallery apps. If a gallery app filters Downloads, open the photo from `Downloads/aniCe` in Files. To replace an older damaged copy, send the original again; aniCe saves a separate copy.

## Progress and recovery

Progress identifies direction, peer and file. Send progress counts receiver acknowledgements; receive progress counts successful local writes. Verification and publication remain visible after the bytes arrive. Android’s ongoing notification shows throttled byte progress for active sends and receives even while the app is open. Its expanded native content includes the current file; its private lock-screen visibility follows Android settings. A file, state, direction or job change updates the notification immediately, while byte-only updates remain throttled. Tap and Cancel stay bound to the original transfer. The separate incoming-offer notice appears when aniCe is in the background. Notification permission controls visibility in the notification shade.

Back or **Continue in background** hides Android’s Share-to-Mac panel without cancelling the job. **Cancel transfer** cancels it explicitly. The share activity remains alive while needed for temporary source-file access; process recreation does not replay a send.

Android's bounded picker lease covers activity-result delivery through the returning activity's foreground handoff, so selecting a file need not tear down the healthy Bluetooth fallback.

On either platform, connection loss pauses an active batch and retains verified partial data and a private checkpoint for up to 15 minutes. Reconnecting to the same trusted peer over LAN resumes after prefix verification. After LAN loss, either device can explicitly continue over BLE. Cancel removes the partial; already-published files remain untouched.

With mutually capable peers, LAN renews its cryptographic session before the lifetime/record limit without closing TCP or replacing the active batch. New chunks and ACKs briefly wait behind authenticated drain barriers and fresh EDHOC/readiness. Transfer capacity, resume and file-confirmation timeouts exclude this bounded maintenance interval; successful renewal neither replays chunks nor restarts checkpoint recovery. Android's approved work lease remains held until the batch finishes or its native owner is lost.

A verified file that cannot be published retains its private partial and publication checkpoint. Restarting aniCe within the checkpoint lifetime reconciles an already-published file or restores the retained bytes for a fresh resume handshake. Cancel, dismissing the failed result or starting another batch discards that retained recovery state; published files are never removed. Hash-mismatched input is not retained for recovery.

Mac background transfer notifications are on by default and can be turned off; their controls are in Settings → File transfer. While aniCe is in the background, they announce incoming offers and confirm a successfully received batch, including automatic receives, after its files are verified and saved. They require macOS notification permission. Ordinary offers expose **Accept**, **Review files** and **Decline**; batches flagged by the filename-extension check expose only **Review files** and **Decline**, and the action handler enforces that rule without accepting them from a banner. Review opens the transfer panel without granting approval. Acceptance/decline checks the original operation again when the deferred action executes. An obsolete alert never approves or declines a successor batch.

**Show in Finder** and the received-result tap open the original saved folder held in memory, not a folder supplied by a notification response or the next batch. Result targets are bounded; startup and normal Quit clear only transfer-owned notices. Late native submissions cannot restore a retired offer. Progress remains in the app, where success identifies the files and save folder. Native dismissal, closing a window and leaving the Edge Drop shelf do not cancel or approve an admitted transfer.

## Limits and references

Only one batch runs at a time. There is no manual pause while a connection is healthy. Prepared offers and verified progress can recover after restart; file selection and unfinished initial hashing cannot. A Mac selection waiting for a route is process-local and is discarded if aniCe quits before the user retries, chooses Bluetooth, or cancels.

Five seconds after its previous probe, a constrained LAN sender retries when an advancing acknowledgement arrives, draining outstanding data first. Slow fallback acknowledgements do not prevent that retry. A confirmed probe within 100 ms restores the negotiated window.

LAN profile 4 supports transfer chunks up to 512 KiB; legacy profile 3 supports up to 262,016 bytes. BLE transfer chunks are 3,072 bytes. These are protocol limits, not promised transfer rates. See the [performance guide](../PERFORMANCE.md), [transfer contract](../../protocol/transfer/README.md), [LAN contract](../../protocol/lan/README.md), and [design guide](../design/DESIGN.md).
