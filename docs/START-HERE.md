# Drive Harbor — initial build candidate

This bundle contains a universal Intel/Apple Silicon macOS app, its source and test evidence. It is approximately 2.2 MB as an app and has no third-party runtime.

1. Copy this bundle to the MacBook Pro and extract it into a visible local folder.
2. Keep archive drives disconnected initially. Open `DriveHarbor.app`. The app appears in the menu bar; it has no normal Dock window.
3. Follow `PRO-ACCEPTANCE.md` with disposable data before enrolling archive drives. In particular, verify actual drive detection, on-request mounting, busy-eject refusal and the dock's ejection behavior.
4. If macOS blocks this locally ad-hoc-signed candidate, use per-app approval where available. Do not turn Gatekeeper off globally or grant broad disk access to hide an error.
5. Read `VERIFICATION.md` for what passed and what remains unverified. `Source` is a source snapshot, not a preconfigured service. `preview.png` shows labelled sample drives, not your actual hardware.

No Pro installation, drive enrolment, mount/eject, startup change or backup configuration has already happened. No job resumes automatically after restart or interruption. Safe eject never means the dock has been powered off, and no software here can certify drive health or replace a separate backup.
