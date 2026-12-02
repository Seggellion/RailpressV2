# Installation identity choices

The existing secure local first Owner remains mandatory and independent of public membership. It never uses Discord or open registration. SMTP/provider failure must not lock the Owner out of staff sign-in or constrained operator recovery.

After Dusk appearance, the wizard presents Membership and Verification. Choose Disabled, Email, Discord, or Email or Discord. The persisted values are disabled|email|discord|both. Both offers either independently verified method, not mandatory dual verification; email_and_discord is deliberately not a spelling alias. Default registration is closed. Selecting a method records a requested policy; a separate unchecked control explicitly enables new registration only when every selected provider is ready. Leave it closed to finish installation without provider credentials. Review and optimistic progress prevent skipped or stale approval.

Host operators configure RAILPRESS_MEMBERSHIP_CONFIG as a canonical absolute0600 JSON file owned by the application user, outside distributable source/releases. The web wizard never accepts provider credentials or tests an arbitrary host. Unconfigured status is actionable and cannot become a green success through an empty options object. Settings > Accounts allows the Owner to revisit requested policy/readiness and explicit activation after setup. Changing it revokes Member sessions/pending proofs, preserving staff sessions.

Example structure (placeholders only; verification flags must stay false until actual operator qualification):

```json
{
  "email": {
    "verified": false,
    "sender": "membership@example.invalid",
    "host": "smtp.example.invalid",
    "port": 587,
    "username": "<host-owned-username>",
    "password": "<host-owned-secret>"
  },
  "discord": {
    "verified": false,
    "pkce_s256_verified": false,
    "client_id": "<registered-application-id>",
    "client_secret": "<host-owned-secret>",
    "callback": "https://your-canonical-origin.invalid/login/members/discord/callback"
  }
}
```

Email supports required STARTTLS587 or implicitTLS465 with peer verification and bounded delivery. Test sender/domain/SMTP/inbox/late-bounce/recovery behavior using separately authorized provider credentials; a successful SMTP submission is not a completed account. Membership email delivery is independent of existing staff password-recovery mail configuration; qualify both before deployment. Real internationalized-mail delivery is provider-dependent and not implied by local Unicode normalization.

Discord requires a confidential registered application, exact canonical HTTPS callback and verified S256 behavior. Request identify and email only when email is required; no bot/guild scopes. Current providers/readiness are visible before explicit registration enablement. Synthetic verification is visibly labelled synthetic, never live verified. A missing method stays unavailable; an explicitly selected alternative can be used without changing policy.

CLI install asks the same nonsensitive policy questions and defaults disabled/closed. Private progress retains no SMTP/client secret, and final review reports requested policy plus actual registration state. Existing in-progress older wizards must revisit/review the newly required Membership step; no implicit open-registration upgrade. Existing installed sites receive disabled/closed defaults through additive schema12 migration. Content exports cannot activate member registration at another site.

Native schema12 fresh diagnostics do not prove a strict-newer compatible core update/revert from schema11. Those native release/clock gates remain open. Actual live mail, Discord callback/PKCE/revocation, hosting/privacy/log retention and M17 activation require separate Owner authorization and proof. No real SMTP send or Discord API request is part of the local amendment fixture.

## LinkedIn confidential web sign-in with mailbox confirmation

LinkedIn uses the strict OpenID Connect profile by default. It sends a one-time nonce and requires the identical value in the signed ID token. A failed strict attempt stays failed.

When the provider cannot supply a transaction-binding nonce or enforce PKCE, the operator can explicitly select `confidential_web_email` for LinkedIn in the owner-only `RAILPRESS_MEMBERSHIP_CONFIG` file. This application profile is a compensating design. It does not provide nonce- or PKCE-equivalent protocol protection. It requires the existing verified `email` transport in the same protected file. Continue to register the exact HTTPS Member and Staff callbacks with the provider. Set `linkedin.authentication_profile` to `confidential_web_email` and leave `linkedin.pkce_s256_verified` false for this profile. Keep credentials in the host's protected file.

Railpress requests `openid profile email` and exchanges the code server-side with confidential client authentication. The alternate profile omits nonce from its request. Both profiles check the expected issuer, client audience, signature, subject and time bounds. If the signed ID token lacks a verified email, the alternate profile can use LinkedIn's pinned UserInfo endpoint only when its subject matches the signed token. The profile requires LinkedIn to mark the email as verified. An account without a provider-verified mailbox receives an error and can retry after verifying an address on LinkedIn.

Following provider authorization, the user opens the confirmation link in the original browser or pastes the mailed code there, then chooses **Confirm and continue**. The short window starts with the OAuth attempt. A link open alone cannot sign in, including opens by mail scanners. A browser with the code alone cannot sign in. Failed delivery or a change to protected configuration, site policy, local session or account authority requires starting again. Configure SMTP delivery and logs for private confirmation messages. Keep reverse-proxy callback logs query-free.

The mail step grants no account authority by itself. Railpress continues to identify linked accounts by LinkedIn subject and client. Matching mailboxes never merge accounts or confer Staff privileges. Linking still requires recent proof of the existing local account. Staff sign-in requires an existing authorized link, and Owner recovery requires the separate one-time operator grant. Pending proofs do not contribute to LinkedIn-only transition readiness. Existing avatar publication consent checks apply after successful authentication.
