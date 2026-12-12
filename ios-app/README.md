# Halfwave for iPhone

The XcodeGen project builds the iOS 17+ app, its WidgetKit/ActivityKit extension, unit tests and UI tests. The Foundation package in `EngineCheck` replays the shared engine vectors and exercises journal storage, recovery, import, notifications and presentation.

Xcode bundles the offline library directly from `catalog/`. After changing `ingredients.json`, `products.sample.json` or `effect-guide.json`, raise the catalogue version and run `node engine/scripts/publication.mjs --lock`: it writes `catalog/publication.lock.json` and copies the four files to `ios-app/Dosewave/Resources/` for SwiftPM (docs/catalog-source.md). Both builds use the same loader. EngineCheck compares the decoded IDs with the repository and `release-check.mjs` checks the copies byte for byte.

## First build on a Mac

1. Check out the complete repository, including `catalog/` and `engine/vectors/`. Install Xcode 26 or later with the iOS 26 SDK and an iPhone simulator runtime. Launch Xcode once to install its components. Select this Xcode in Settings → Locations → Command Line Tools.
2. From the repository root, run the following commands. All three Node checks are required before building. The static check verifies source membership, localized literals and the public Release medication gate.

   ```sh
   brew install xcodegen
   cd ios-app
   xcodebuild -version
   node scripts/l10n.mjs --check
   node scripts/release-check.mjs
   node scripts/static-check.mjs
   swift test --package-path EngineCheck
   xcodegen generate
   xcodebuild -list -project Dosewave.xcodeproj
   xcodebuild -scheme Dosewave -showdestinations
   open Dosewave.xcodeproj
   ```

3. Pick **Dosewave** and an installed iPhone simulator. Run Product → Test, then Product → Run. For the equivalent CLI test, copy the simulator UUID from the destinations above.

   ```sh
   SIMULATOR_ID='<installed iPhone simulator UUID>'
   xcodebuild -project Dosewave.xcodeproj -scheme Dosewave -configuration Debug \
     -destination "platform=iOS Simulator,id=$SIMULATOR_ID" test
   ```

4. For a physical iPhone, sign into the owner's Apple Developer account in Xcode Settings → Accounts. In **Signing & Capabilities**, select the registered team and automatic signing for both **Dosewave** (`app.dosewave.ios`) and **DosewaveWidgets** (`app.dosewave.ios.widgets`). Register or assign **group.app.dosewave** to both identifiers and enable **HealthKit** on the app identifier. Use the matching provisioning profiles. Team and IDs are configured in `project.yml`. Select the paired device, enable Developer Mode and run the app. A missing App Group prevents the widget migration and privacy checks from passing.
5. Before an archive, select the owner's next unused build number in `project.yml` and regenerate the project. Use Release with the repository's default compilation conditions. `MEDICINE_GUIDANCE` is internal. Label scanning requires **both** Debug and `LABEL_SCAN`. The default build needs no service key, camera or photo-library permission. Use Product → Archive with **Any iOS Device (arm64)** or run

   ```sh
   xcodebuild -project Dosewave.xcodeproj -scheme Dosewave -configuration Release \
     -destination 'generic/platform=iOS' -archivePath "$PWD/build/Halfwave.xcarchive" archive
   APP="$PWD/build/Halfwave.xcarchive/Products/Applications/Dosewave.app"
   EXT="$APP/PlugIns/DosewaveWidgets.appex"
   for bundle in "$APP" "$EXT"; do
     plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist"
     plutil -extract CFBundleVersion raw "$bundle/Info.plist"
   done
   codesign -d --entitlements :- "$APP"
   codesign -d --entitlements :- "$EXT"
   plutil -lint "$APP/PrivacyInfo.xcprivacy" "$EXT/PrivacyInfo.xcprivacy"
   ```

   In Organizer, generate the Privacy Report and inspect the embedded extension, capabilities, manifests and purpose strings. Archive validation, signing and any subsequent distribution require the owner's account.

## First manual checks

Use the EngineCheck two-year journal benchmark on the same machine to compare first-render calculation times.

Use a test device and synthetic records. UI tests pass `-uitest-reset` and erase the test installation's journal. Test upgrade and recovery separately, without that argument.

- **Offline installation.** Start in airplane mode, record an espresso, undo it, log another and reopen History. Browse cold, create a product, edit an entry and open Settings → See an example. The example owns an in-memory journal. Monitor app network traffic through launch, foregrounding, browsing, Health import and the example. The explicit **Refresh library** action requests the public catalog with GET. A wiki link opens the chosen page.
- **Update and recovery.** Install over a synthetic old journal with the same bundle ID. Verify historical names, sources, times and amounts. In a disposable simulator stop the app, locate its data directory with `xcrun simctl get_app_container booted app.dosewave.ios data` and inspect `Library/Application Support/dosewave-state.json`. Save two distinct changes to produce `.json.previous`. Introduce an unknown feedback rating in a test copy of the main file. Relaunch and foreground the app repeatedly. Verify that the original bytes survive, a dated sibling is created, and Health sync cannot write. Test retry, recovery of readable entries, previous version, and cancellation of starting an empty journal. With a locked file, unlock and retry.
- **Medication facts.** Enter a medicine and a supplement containing the same medicine. Try an unknown quantity followed by two servings of the historical 400 mg ibuprofen product. Inspect the confirmation, cancel it and repeat before recording. Check History, Today, preview, widget, Live Activity and notifications with old settings enabled. Public screens keep medication records factual and give no next-dose time.
- **Health and backup on iPhone.** Check permission denial and partial authorization. On iOS 26 use a test medication and imported caffeine alongside a manual coffee. Check an event with no quantity and a manual product mapping. Share the JSON to local Files and inspect its contents, including IDs, names, sample UUIDs, fitted parameters and mappings. Import the export on a clean test installation. Settings → Erase Health data from Halfwave removes local imports and stops the import switches. Reopen and foreground the app and check its widget. For nutrient updates, revoke access to one of two types and retry after restoring it. Check the new amount, the removed type and the surviving sample links. Legacy UUIDs whose types Health cannot return stay pending. Original records in Apple Health remain under the person's control.
- **Device storage.** Inspect Data Protection and backup exclusion on Application Support and the App Group's `JournalWidget` directory. Exercise a Finder backup/restore on the test device and an iCloud backup/restore on an authorized test account. Confirm absence of the journal, its previous version, dated copies, and private widget files. Check the pre-unlock state, old `snapshot.json`, old Live Activities and notifications after upgrading. Previously created device backups are managed separately by the owner.
- **Clock and language.** With the Europe/Vilnius time zone, check 23:00 on March 29 and October 25, 2026, a drink crossing midnight, half a serving, and a deleted entry. A scheduled reminder skips a missing local clock time and uses the first instance of a repeated hour. Change two reminders quickly and verify that only the last plan remains. Repeat the main flows in English, Russian and Lithuanian with Dynamic Type and VoiceOver.

## Submission worksheet

| Target | Frameworks and data | Archive check |
|---|---|---|
| Halfwave | SwiftUI, UIKit, Observation and Foundation for the journal, HealthKit for optional device access, UserNotifications for user-selected times, ActivityKit/WidgetKit for local surfaces, UniformTypeIdentifiers for explicit local import and sharing. The frameworks actually linked are listed in the archive. | HealthKit and App Group entitlements, local Health purpose strings and the app privacy manifest. |
| Widget and Live Activity | WidgetKit, SwiftUI, ActivityKit and Foundation. Reads pregenerated local data from the App Group. | Matching App Group, extension privacy manifest, privacy-safe text after upgrade. |

Legacy tuning did not record whether sleep thresholds, fitted half-lives and fitted EC50 values used imported observations. Export and local Health erasure omit those override fields. Manual journal entries and other overrides are retained.

The source inventory contains no third-party SDK, analytics, tracking, UserDefaults, AppStorage or file-timestamp reads. Filenames use the current clock when creating recovery copies. Both manifests declare empty collected-data and required-reason API lists. Reconcile these declarations with the final archive and its Privacy Report.

**Draft App Privacy answers.** Tracking: no. Health and fitness data, journal entries and product mappings are processed on device. The default export excludes Health records and Health-derived settings. Sharing the file is initiated by the person. For the public catalog GET and external website links, the owner must confirm actual server access-log retention, operators and purposes before finalizing the collection, linkage and diagnostics answers in App Store Connect.

**Draft Review Notes.** Launch offline and select Double espresso → Save & log now → History. Open Substances and search for ibuprofen to record a medication fact with an unknown amount. Settings → See an example opens synthetic entries separately from the personal journal. Health access is optional. Medication import requires iOS 26. The app shows approximate population-based effects and does not determine a person's next dose or fitness to drive.

**Screenshots.** Use a clean simulator with synthetic entries. Capture Today after logging coffee, the History day, the substance search and the isolated example. The UI test attachments include `today`, `edit-entry`, `substance-search`, `isolated-example`, `medicine-fact` and localized Today screens. Review all visible text, system time, status bar, and actual device sizes before submitting images.
