# Open the Inbox on the phone

The Plannotator Inbox listens on `127.0.0.1` of this Mac. You open it on the phone in one of two ways. wStack never sets up either one for you.

| Way | You need | Phone address |
|---|---|---|
| Tailscale | Tailscale on the Mac and the phone, one account | your tailnet name |
| Cloudflare Access | A domain on Cloudflare, a Zero Trust team | `plannotator-<6 hex>.<your domain>` |

## Tailscale

Run `plannotator inbox --tailscale`, or turn on "Over your tailnet" in the Inbox Settings. Only your own Tailscale account can open it.

## Cloudflare Access

Cloudflare Access puts a sign-in page in front of the Inbox. Only your e-mail address gets through, with a one-time PIN. The phone needs no app.

Do these steps once:

1. Install the tunnel client: `brew install cloudflared`.
2. In the Cloudflare dashboard, turn on Zero Trust. The Free plan is enough, but Cloudflare asks for a card.
3. Make an API token with these four scopes:
   - Account: Cloudflare Tunnel Edit
   - Account: Access: Apps and Policies Edit
   - Account: Access: Organizations, Identity Providers, and Groups Edit
   - Zone: DNS Edit, for your domain
4. Run `CLOUDFLARE_API_TOKEN=<token> plannotator inbox cloudflare-access setup --email <your e-mail>`. If the token sees more than one domain, add `--zone <domain>`. Plannotator does not save the token, so a short expiry is fine.
5. Open the URL that setup prints, or scan its QR code, and sign in with the PIN from the e-mail. The sign-in lasts 24 hours.

Setup makes a named tunnel, an Access app with one "owner only" rule, and two DNS records: one name for the Inbox, and `<label>-s.<domain>` for review sessions. Before it turns the feature on, it checks that a visit with no sign-in fails. If a step fails, it removes what it made.

Know these limits:

- The tunnel runs only while the Inbox runs. When the Mac sleeps, the phone gets a Cloudflare error page.
- The agent terminal of the Inbox does not work through Cloudflare, because the tunnel does not pass WebSockets.
- You cannot use Cloudflare Access and `--tailscale` together.
- All review sessions share one hostname, at `/s/<key>/`.

Check the state with `plannotator inbox cloudflare-access status`. To remove the tunnel, the Access app, and the DNS records, run `plannotator inbox cloudflare-access teardown` with the token again. Teardown keeps the one-time-PIN login method in Zero Trust.

Source: plannotator 0.29.19, `docs/agent-guides/inbox-cloudflare-access.md` and `apps/marketing/src/content/docs/reference/inbox.md` in backnotprop/plannotator.
