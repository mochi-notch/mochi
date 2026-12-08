# Tasks

Local tasks work without an account. New tasks default to 11:59 PM local time.
Choose a date and time when adding a task,
or turn off **Due** to leave it unscheduled. Click a task's deadline to change or
remove it. Existing tasks retain their saved deadlines until edited.
In **Prior Tasks**, click the green checkmark to mark a task incomplete and return
it to the active list with its deadline intact.
The original task snapshot is retained for rollback to older builds; new edits
use a separate versioned store. An older build will show that original snapshot.

Urgency depends on the time remaining, rather than when the task was added:

- More than 3 hours: green.
- 3 hours or less: yellow.
- 1 hour or less: red.
- At or after the deadline: overdue.
- No deadline: neutral.

## Optional Google Tasks import

Open **Tasks → Google Tasks** (the cloud button) to connect. Mochi requests only
`https://www.googleapis.com/auth/tasks.readonly`. It does not use the Google
account from another app and never connects automatically without consent.

Import includes all task lists, scheduled and unscheduled tasks, and completed
tasks. Refresh manually or leave the Tasks tab open to refresh every 5 minutes.
Pagination is supported for both lists and tasks. A failed request leaves the
last complete snapshot available. Access and refresh tokens are stored in
Mochi's Keychain item, not preferences or the repository.

Google's API exposes a scheduled **date**, but cannot read or write its time.
Mochi uses the **Time for imported dates** setting (initially 6 PM local time).
The Google calendar date is preserved across time zones. Undated tasks remain
unscheduled. Clicking an imported task's deadline saves a local override that
survives later refreshes and changes to the default import time.

Completion and deletion in Mochi are local. Completing a task in Google also
moves its Mochi copy into history; completing it in Mochi does not change Google.
Local completions stay in history if Google later reopens the task. Reopening a
task in Mochi keeps it active on later refreshes, without changing its status in
Google. Tasks deleted
in Mochi stay dismissed on refresh. Tasks removed in Google disappear from the
active list after a successful refresh; completed history is retained.

**Disconnect** removes the saved credentials and keeps imported tasks as local
copies. It does not revoke Google's grant; that can be removed in the Google
account's third-party connections. Reconnecting after disconnecting imports new
copies. **Reconnect** without disconnecting preserves the existing import IDs,
deadline overrides, local completions, and dismissals.

## Configure sign-in for development

Google authentication needs an OAuth client registered for Mochi. Until one is
included in a release, the connection panel offers **Choose Client & Connect…**:

1. Create a Google Cloud project for Mochi and enable the **Google Tasks API**.
2. Configure Google Auth Platform branding, audience, and data access. Add the
   read-only Tasks scope above. While the app is in testing, add the Google
   account used for testing to the test-user list.
3. Create an OAuth client of type **Desktop app** and download its JSON.
4. In Mochi, choose that JSON, then complete Google's consent flow in the browser.

The JSON must contain an `installed` client. Web, Android, and iOS clients are
not accepted. Mochi uses PKCE (S256), random state validation, and a short-lived
listener bound to `127.0.0.1` on a random port. The callback times out after
3 minutes and can be cancelled from the connection panel. Tokens are exchanged
only with Google's fixed HTTPS endpoint. Imported JSON endpoints are ignored.

For a public release, register the project's production desktop client and
provide its JSON as the bundle resource `google-tasks-client.json`. The filename
is ignored by Git; supply it through the release build environment. Handle the
Google consent-screen verification and privacy-policy requirements before
advertising sign-in to the public. A testing project can have short-lived
refresh tokens, so occasional reconnection during testing is expected.
See [the public launch checklist](GOOGLE_TASKS_LAUNCH.md) for shared-client builds
and the one-time Google verification work.

## Validation

With Xcode, run `./scripts/test.sh all`. With Command Line Tools, run
`bash scripts/test-tasks.sh` for isolated checks of deadlines, migration,
time zones, import merging, API pagination/failures and OAuth input validation.
The focused script uses fixture responses and does not contact Google or change
Mochi's real preferences. It does not replace an end-to-end consent test.

References: [Task fields](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks),
[desktop OAuth](https://developers.google.com/identity/protocols/oauth2/native-app).
