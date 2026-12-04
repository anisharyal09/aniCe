# Mac file transfer notifications and companion activity

## Context

Incoming offers need a discovery path while aniCe is backgrounded. Approval, progress and recovery remain available in the main window and menu-bar companion independently of notification permission.

## Decision

### Background offers

- `AppDelegate` owns the shared `UNUserNotificationCenterDelegate` and registers transfer categories alongside Messages and Find Device. Responses route to the existing feature owner.
- **Background transfer notifications** and **Play sound** default on. Files and Settings edit the same local preferences. macOS notification authorization is requested when an enabled background notice is posted; denial never gates transfer execution.
- Post one `FILE_TRANSFER_OFFER` (or `FILE_TRANSFER_OFFER_REVIEW` when flagged by filename extension) notice per batch only while aniCe is inactive. Show authenticated peer name, file count and total size; omit peer-supplied filenames.
- For ordinary offers, **Accept** uses the saved receive destination, **Review files** opens the offer in the main window, and **Decline** rejects it. Batches flagged by filename use a review-only category; the handler also refuses **Accept** on these offers.
- Accept and Decline validate the notification's token and operation against the pending batch. The transfer owner serializes decisions while preparation or submission is suspended. Review has no approval effect.
- Pause, resume and failure are shown in the app. Verified receives can post a completion notice with **Show in Finder** for the actual saved folder. Startup removes only transfer-owned notices. See [File Transfer](../../../features/FILE_TRANSFER.md).

### Companion activity

- Show active playback and transfer together, separated by a divider; use no pages, counters or swipe gestures.
- Show connected peers while any are connected, otherwise saved peers. Keep Send files compact and available only for a compatible ready target; preparation and active transfer replace the idle action.
- Preserve the companion across modal file selection and restore focus afterward. Dismissing the companion does not cancel work.
- Keep Open aniCe in a persistent footer. The companion overflow exposes Settings; the status-item context menu exposes Open aniCe, Manage devices and Quit.

### Destination reporting

`MacTransferModel` retains actual published file URLs and the receive folder through cleanup until explicit dismissal. Result presentation uses the verified publication destination rather than a tentative picker choice.

## Consequences

Notification preferences affect presentation only. Approval, transport ownership and file publication remain with the existing transfer owner. Destination writes remain subject to macOS filesystem and TCC access; failures surface through the transfer state.
