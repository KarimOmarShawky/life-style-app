# Dayshield email deliverability and Google Play closed test

## Email confirmation: what is ready and what is not

The backend already has verification-first registration behind
`REQUIRE_EMAIL_VERIFICATION`. Keep it `false` in production until a real
transactional email provider and an owned sending domain are configured.
No code change can guarantee inbox placement; deliverability is mostly
domain authentication and sender reputation.

Before enabling the flag:

1. Secure the domain first (for example `dayshield.app`) and create a
   dedicated sending subdomain such as `mail.dayshield.app`.
2. Choose a transactional provider (Resend, Postmark, Amazon SES, or
   similar) and verify the domain in that provider.
3. Publish the provider's SPF and DKIM records exactly as given, then add
   DMARC for the root domain, starting monitored and tightening later:
   `v=DMARC1; p=none; rua=mailto:dmarc@dayshield.app; adkim=s; aspf=s`
   Move to `p=quarantine`, then `p=reject`, only after reports show all
   legitimate mail aligned.
4. Align `EMAIL_FROM` with the verified domain, for example
   `Dayshield <no-reply@mail.dayshield.app>`, and set the provider SMTP
   host/user/password in the hosting platform's environment variables.
   Never commit those values.
5. Send test mail to Gmail, Outlook and Yahoo accounts; check
   Authentication-Results for SPF/DKIM/DMARC pass and confirm the message
   is not in Spam. Fix DNS before inviting testers.
6. Only then set `REQUIRE_EMAIL_VERIFICATION=true` in production and
   register a fresh account end to end on a real device.

The app keeps the confirmation code/token entry inside Dayshield with
one-time-code autofill hints, so the user does not need to leave the app
flow except to read the email itself.

## Google Play closed test reality check

For a new personal Play Console account, production access requires a
closed test with at least 12 testers opted in continuously for 14 days.
A 4-5 day test is useful rehearsal, but it does not replace the 14-day
requirement.

Karim still needs to provide or approve:

- Play Console account ($25 one-time) and identity/device verification.
- Developer name and public contact email for the store listing and
  privacy policy.
- A fresh release signing key kept outside the repo, with a safe backup.
- The final `applicationId` decision before first upload (currently
  `com.lifestyle.app`; it cannot change after upload).
- A public HTTPS backend for testers, with production environment values
  set on the host, plus the manual Neon SQL steps already documented.
- Privacy policy URL, Data safety answers, content rating, Accessibility
  declaration and a short reviewer video for Focus Shield.
- 12 tester Google-account emails who will install and stay opted in for
  14 continuous days.
- A reviewer test account for App access.
- Domain/handle/trademark securing for Dayshield before public launch.

Sequence: merge this PR only after Karim approves, build a signed AAB,
upload to closed testing, invite the 12 testers, keep them opted in for
14 days while fixing device issues, then apply for production access.
