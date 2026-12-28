# Ledger for iOS — v1.2.0
Native iPhone expense tracker built with SwiftUI, Swift Charts and GitHub Actions.
Google Sheets stays the source of truth. No endpoint, key, personal records or spreadsheet ID is included.

## Included
- Overview: current active-ledger balance, monthly income/spending/net, categories and recent activity.
- Searchable history with calendar month and type filters, including historical transactions.
- Personal income/expense entry; edit/delete eligible active ledger rows.
- Household pending expenses, add/edit/delete pending rows, copy reimbursement summary, confirm a request, payment history.
- Durable offline queue, local cached snapshot, operation receipts and conflict checks.
- Auto-sync on foreground, restoration of network connectivity and periodically while active.
- Adaptive light/dark native interface, app icon, INR and IST dates.

## Safety / semantics
The active balance is SUM(Expenses income)-SUM(Expenses expense), matching your existing dashboard.
History uses reporting month and only Record type = Transaction; archived carryovers and opening
balances are not monthly income. Archived transactions and opening balances are protected (read-only);
requested/paid household expenses are protected by your existing batch logic.
Undated transactions can be viewed using the All dates filter, but are excluded from monthly statistics.
There is no budget cap. Current balance is not a direct bank-account balance.
The app uses eventual sync: queued local changes are projected into the dashboard; sync status is displayed.

The iOS app stores the API key in Keychain and a cache/queue in its application support folder.
LiveContainer guest apps do not have equivalent isolation to independently installed apps; use only
trusted guest apps. A reinstall or clearing container data can lose unsynced changes. Sync before
removing or updating your container. Auto-sync cannot be guaranteed after iOS suspends the app.
Google Sheets manual edits are not protected by Apps Script locks; avoid concurrent manual changes.
The app uses transaction revision checks, a lock and atomic operation receipts to prevent duplicate
app writes when network responses are lost. Existing Shortcut routes remain unchanged.
An edit can be rejected if the row changed or contains formulas. Review the sheet and discard the
stale queued operation from Settings only after verifying whether it was applied, then add/edit again.

## Update to v1.2.0
- Clearer sync error handling with categorized hints, failing-item labels, best-effort refresh on conflict or partial progress, and inline Queued/Failed badges in Settings.
- More reliable networking with a dedicated ephemeral URLSession, clearer HTTP/network error messages, a single retry for transient drops on idempotent requests only, and Keychain rollback on local persist failure.
- Faster syncing: drains queued operations before a single snapshot refresh (`N + 1` instead of `2N + 1`), auto-syncs only on offline-to-online transitions, throttles empty periodic syncs, and skips auto-retrying permanent errors.
- Shows last synced time (IST) in the sync indicator and Settings, and displays Pending sync / Sync failed badges across rows and the transaction detail sheet.
- Adds a category filter dropdown and Reset filters button in Transactions, an accessibility label on the Add button, and readable `Jan`–`Dec` labels on the Analytics bar chart.
- Reads the app version dynamically from `Info.plist` in Settings.
- No backend update is needed if the v1.0.1 backend is already deployed.

## Update to v1.1.0
- Item suggestions use existing personal or household history locally; choosing a personal item
  fills a previously consistent category only when the category field is blank.
- Tap any category on Home or Analytics to see its individual expenses.
- Compare selected-month spending with the preceding month. For the current month the comparison
  uses the same number of elapsed calendar days in both months, with the compared dates shown.
- No backend update is needed if the v1.0.1 backend is already deployed.

### Install directly on iPhone
Open the repository’s Releases page on your phone, select the newest stable release and
download the versioned .ipa asset directly. Open it from Files in LiveContainer. No Actions
ZIP extraction or WhatsApp transfer is needed. Sync pending changes before upgrading and
keep the existing guest app data.

## Update to v1.0.2
The Add transaction and Add household expense buttons stay above the tab bar while you scroll.
If the v1.0.1 backend is already deployed, no Apps Script changes are required for this update.
Download the versioned IPA from GitHub Releases and update the existing LiveContainer guest
without clearing its data. Sync pending operations first.

## Releases
Pull requests targeting `main` automatically run model tests, backend tests, `xcodegen`, the
signed-disabled iOS Release compile, and IPA packaging checks without publishing a release.
The CI version check validates `MARKETING_VERSION` and numeric `CURRENT_PROJECT_VERSION` in
`project.yml` and fails if `App/Editor.swift` hardcodes a numeric `Version` value.
Each new marketing version merged to `main` publishes a GitHub Release only after the build
and packaging check succeed, attaching the versioned IPA and matching `ExpenseAppAPI.gs`.
A release for an existing version is never overwritten. Add release notes under
`ReleaseNotes/vX.Y.Z.md`. Build artifacts remain available in Actions as a fallback.

## Update from v1.0
Replace only the existing ExpenseAppAPI.gs in your Apps Script project with the updated file
from this repository. Save, then edit the existing deployment and select New version.
Keep the same /exec URL and the existing receipt sheet. Do not run setup again.
The update permits the unused row's exact TODAY date template to become a fixed date;
it preserves the running balance formula and all other formula checks. Existing queued
transactions can be retried using Refresh in v1.0, before upgrading the IPA.
Do not re-enter or discard queued transactions or clear the app data while pending.
After the queue reaches zero, update the app in the same LiveContainer without deleting
its data. v1.0.1 also focuses the amount keyboard for new entries and removes the
category suggestion button.

## Stage 1 — Build IPA
Create a new public empty GitHub repo (e.g. ios-expense-tracker).
Extract this ZIP, open the folder containing project.yml in VS Code.
Run:
    git init
    git add .
    git commit -m "Initial Ledger iOS app"
    git branch -M main
    git remote add origin https://github.com/abaan0/ios-expense-tracker.git
    git push -u origin main
In GitHub Actions, open Build Ledger IPA. Download Ledger-IPA artifact after green tick.
Extract Ledger.ipa and import into LiveContainer.
No Mac subscription needed. IPA is unsigned; LiveContainer signs/runs it.

## Stage 2 — Test copy
Read Backend/INSTALL.txt. Make a copy of your Google Sheets and bind/copy the existing project
including Code.gs, MammaExpenses.gs and DashboardV2.gs. Set the copy's SHEET_ID to the copy ID,
configure a new test key, enable the Advanced Sheets service if missing, and deploy the copy.
Do not connect to the production sheet until you finish the test checklist.
The app uses the existing /exec URL and 64-character key entered at runtime in Settings.
Do not share them in chat, commit them, or put them in a URL query string.

## Stage 3 — Confirm behavior on copy
1. Connect: compare current balance, month totals, historical month totals, and categories to the sheet.
2. Add one expense and income; verify columns A-D,F-H, untouched balance array formula in E.
3. Edit and delete test rows; verify only the targeted row is changed.
4. Add two household expenses, copy summary, add another expense, settle previous request; verify
   the new entry remains pending. Confirm payment appears grouped once.
5. Airplane mode: add a transaction, reopen app, ensure it remains queued; turn internet on,
   let the app sync, check exactly one corresponding row.
6. Simulate competing change from Shortcut/Sheets, confirm stale edits refuse to overwrite.
7. Check existing Shortcuts still add and summarize normally.
8. Test dark/light mode and relaunch persistence in LiveContainer.

## Stage 4 — Production
After the copy passes, add the API module and route to the existing production project, run setup,
redeploy a NEW VERSION of the existing deployment, enter production URL/key in app Settings.
Ensure all test queue operations are synchronized or reviewed before switching endpoints.
The app does not need rebuilding when the API URL/key changes.

## Validation status
Backend mock tests passed locally in Node.js. Swift tests and native compilation are configured
in GitHub Actions; they must run on the Mac runner. Real Apps Script deployment, LiveContainer
compatibility, Keychain behavior, and production integration are not verified yet.
