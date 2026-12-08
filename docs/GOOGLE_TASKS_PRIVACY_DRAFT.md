# Google Tasks privacy notice — draft

Maintainers: review this notice before publication. It describes the current
Google Tasks integration, not every Mochi feature. Combine it with the app's
full privacy policy, add the operator's support contact and an effective date,
and host it on the same domain as the public Mochi homepage. This file alone
does not configure Google verification.

## Connecting Google Tasks

Connecting Google Tasks is optional. Local Mochi tasks work without a Google
account. When you choose Connect Google Tasks, you sign in through Google's
website and decide whether to give Mochi read-only access to your tasks.
Mochi does not receive your Google password.

## Information accessed and used

Mochi requests the `https://www.googleapis.com/auth/tasks.readonly` permission.
It requests task-list IDs and names, task IDs and titles, scheduled dates,
completion status and completion timestamps, and deletion status. These fields
let Mochi display your tasks and completion history, apply local deadlines, and
refresh the displayed list. The integration does not request task notes,
attachments, Gmail, contacts, or Google Calendar access.

Google only exposes scheduled dates through its Tasks API. Mochi adds a local
time using your chosen setting, or an individual deadline override. These
deadlines, completions, and dismissals in Mochi do not modify Google Tasks.

## Storage and sharing

Task copies, deadlines, completion history and dismissal IDs are stored locally
on your Mac in Mochi's preferences. Google access and refresh tokens are stored
in macOS Keychain. Your device and backup settings determine who can access
local data and its backups.

The integration communicates directly with Google's authorization and Tasks
services. Google Tasks data is not sent to a Mochi server, advertising service,
analytics service, or AI provider. Mochi does not sell this data or use it to
train AI models. Google Tasks data is only used for the task features you choose.

Mochi's use and transfer of information received from Google APIs will adhere to
the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
including its Limited Use requirements.

## Disconnecting and removing data

You can disconnect in the Tasks tab's Google Tasks panel. Disconnecting deletes
Mochi's saved Google connection from Keychain and stops refreshes. Imported tasks
remain as local copies, with their Google linkage and dismissal IDs removed.
You can delete those copies from the active and prior-task lists.

While connected, deleting an imported task removes its local task entry and
keeps a dismissal ID so it does not reappear on refresh. Disconnecting clears
these IDs. Completing or reopening a task in Mochi is a local choice and
survives later refreshes.

You can revoke the app's Google authorization at any time through your
[Google account's third-party connections](https://myaccount.google.com/connections).
Removing local copies does not delete their originals in Google Tasks. Removing
the app does not necessarily remove macOS preferences or device backups.

## Contact

Before publication, add the project operator's working support email here and
use that same support contact on Google's consent screen.
