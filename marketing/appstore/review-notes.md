# App Review Notes（回应 Guideline 2.1 - Information Needed，2026-12-05）

粘贴到 App Store Connect → 1.0 → App Review Information → Notes。录屏作为附件上传（或在第 1 条里换成链接）。

---

CHANGES SINCE THE 5.2.5 REJECTION (December 14)
Apple Pencil has been removed from the subtitle and keywords in every localization. The description mentions Apple Pencil only by its full name, to say the app supports it; every feature also works with a finger. The screenshot captions no longer say "Pencil", and the brush panel's hint in the app (visible in the brush screenshots) now says "tilt the pen". That hint change is the only difference in build 1.1 (8). As explained on December 8, the app needs no hardware or accessory: the brush, ink and paper are all drawn on screen.

1. SCREEN RECORDING
Attached is a screen recording made on a physical iPad running the latest iPadOS. It starts at app launch and shows the typical flow: the Gallery with the sample works, opening a sheet on the desk, dipping the brush in the inkstone and writing, replaying the writing, buying Hanmo Pro (the in-app purchase), then exporting the replay as a video and sharing it. The app has no accounts, no sign-in and no user-generated content shared with other users, so there is no registration, deletion, reporting or blocking flow to show.

2. PURPOSE AND AUDIENCE
Hanmo is a realistic Chinese brush-calligraphy desk for iPad and iPhone. It is for people learning or enjoying East Asian calligraphy who don't have brush, ink and paper at hand, or want to practise without the mess. The ink behaves like real ink: it runs out on the brush, bleeds into rice paper, leaves dry-brush texture and dries over time. Users can trace over a copybook image, keep their works in a gallery and replay each piece stroke by stroke.

3. HOW TO USE
No account, login or sample file is needed; the app works fully offline.
- Launch: the app opens on the Gallery, which holds ten sample works and the user's own works. Tap + to start a new sheet, or tap a work to open it on the desk.
- On the desk the brush starts dry, so first move the brush tip into the inkstone (dip ink), then write on the paper with Apple Pencil or a finger.
- The water pot washes the brush; the top bar has undo/redo, eraser, paper and brush settings, and a back button to the Gallery.
- To replay the writing, use the play button in the desk's top bar or long-press a work in the Gallery.
- Free version: up to 5 of the user's own works (samples don't count).
- Hanmo Pro (non-consumable IAP, product ID so.oooo.hanmo.pro) unlocks unlimited works, MP4 export of the replay and iCloud sync. Buy or restore it from the Pro prompt that appears when the limit is reached, or from Settings (gear icon in the Gallery).

4. EXTERNAL SERVICES
- Apple StoreKit (In-App Purchase) for Hanmo Pro.
- Apple iCloud (iCloud Drive / CloudKit container iCloud.so.oooo.hanmo) for optional sync, Pro only, off unless the user turns it on.
No third-party SDKs, analytics, advertising, AI services or own servers are used. All rendering and ink simulation runs on device (Metal).

5. REGIONAL DIFFERENCES
None. The app works the same in all regions; only the interface language changes (localized into 19 languages).

6. REGULATED / THIRD-PARTY MATERIAL
Not a regulated industry. The sample works are classical texts in the public domain (e.g. Li Bai's "Quiet Night Thoughts", the Thousand Character Classic, a classical haiku), written by the developer or rendered with the app's own brush engine. Copybook images are chosen by the user from their own photo library.

---

# 回复 Guideline 2.1 - Information Needed（要求配套硬件的演示视频，2026-12-08）

审核员以为 App 要配一支实体毛笔之类的硬件（en-US 副标题写的是 "Ink, paper and a real brush"）。已于 2026-12-08 在 Resolution Center 发出（en-US 副标题同时改为 "Lifelike ink, paper and brush"）：

---

Hello,

Thank you for the review. Hanmo does not use, pair with or require any designated hardware or external accessory. There is no pairing process: the app has no Bluetooth, no External Accessory protocols and no connection to any device.

The brush, the ink, the inkstone, the water bowl and the paper are all drawn on screen. "Real brush" in our previous subtitle described how realistic the on-screen brush behaves; it is not a physical product. We have reworded the subtitle to "Lifelike ink, paper and brush" so it can't be read that way.

Input is the standard touchscreen: the user writes with a finger, or optionally with Apple Pencil, which the app supports like any drawing app but does not require. Every feature works with a finger only.

The screen recording attached in the App Review Information section, made on a physical iPad, shows the entire workflow: launch, the Gallery, dipping the brush in the on-screen inkstone, writing, replaying the writing, purchasing Hanmo Pro and exporting the replay as a video.

Best regards
