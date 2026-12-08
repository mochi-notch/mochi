# Public Google Tasks sign-in

The intended flow is **Tasks → Google Tasks → Connect Google Tasks → Google
consent → imported tasks**. Users do not create Cloud projects or choose JSON
files. Google Tasks stays optional and read-only.

## Prepared in the app

- Desktop OAuth with PKCE and loopback callbacks; tokens stay in Keychain.
- A bundled desktop client takes priority when reconnecting, allowing migration
  from a development client to the production registration.
- Build scripts validate the desktop client and bundle only its app-registration
  fields. They reject user access/refresh tokens. The registered desktop client
  is a public client distributed with the application; it is not a user's login.
- Local completions, reopened tasks, deadline overrides and dismissals survive
  import refreshes.
- Tasks API requests select only the fields used by the feature, excluding notes.

## One-time project setup

1. Choose a production domain and a working maintainer support email. Publish a
   Mochi homepage explaining the app and linking its privacy policy. The policy
   must describe the whole app; [the Google Tasks draft](GOOGLE_TASKS_PRIVACY_DRAFT.md)
   provides this integration's current behavior. Review it before publication.
2. Verify the domain's ownership in Google Search Console using a Google account
   that owns or edits the production Cloud project.
3. Create a separate production Cloud project, enable Google Tasks API, and
   create an External OAuth configuration with a Desktop app client. Keep the
   existing project for development/testing.
4. Fill in branding with the app name, support/developer contacts, homepage,
   privacy URL and authorized domain. Declare only `tasks.readonly` for this
   integration and follow the scope classification shown in Data Access.
5. Complete brand verification. Submit the requested data-access justification
   and consent/feature demonstration through Verification Center. Resolve any
   Google review requests before advertising unrestricted public sign-in.
6. Set the audience to production when ready. This is a Cloud-side step; bundling
   JSON or changing a build flag does not change publishing/verification status.
7. Test a signed build with an account outside the test-user list, then verify
   refresh after restart, disconnect, authorization revocation and reconnection.

Suggested scope justification:

> Mochi optionally displays the user's Google task lists, task titles, scheduled
> dates and completion status in a macOS panel. The user initiates sign-in and
> grants read-only permission. Data is fetched directly from Google and cached
> locally. Mochi does not modify Google tasks. No narrower Tasks API scope supports
> listing the user's tasks. Task notes are excluded from API responses.

The demonstration should show the app's Connect button, Google consent and app
identity, task import, local deadline controls and Disconnect. Do not include
passwords, authorization codes, refresh tokens or unrelated personal tasks.

## Include the shared client

Download the production **Desktop app** client JSON. Configure a local ignored
resource once:

```sh
python3 scripts/prepare-google-tasks-client.py /path/to/downloaded-client.json \
  Mochi/Mochi/Resources/google-tasks-client.json
```

Or supply it to the build without copying into the source tree:

```sh
MOCHI_GOOGLE_TASKS_CLIENT_FILE=/path/to/desktop-client.json ./scripts/dev.sh build
```

For CI, write the client JSON from build configuration to a temporary file, set
`MOCHI_GOOGLE_TASKS_CLIENT_FILE`, and remove the temporary file after packaging.
Do not use a user's OAuth connection or tokens as the input. Client values are
never printed by the staging script. Do not include the downloaded JSON in Git.

Stable release packaging requires a configured client. An unconfigured beta can
still be built, but its notes must not advertise public Google sign-in. Supplying
a testing client satisfies packaging validation only; Cloud publishing and
verification remain manual release checks.

References: [OAuth production policies](https://developers.google.com/identity/protocols/oauth2/production-readiness/policy-compliance),
[verification requirements](https://developers.google.com/identity/protocols/oauth2/production-readiness/sensitive-scope-verification),
[desktop OAuth](https://developers.google.com/identity/protocols/oauth2/native-app).
