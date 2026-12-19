# Bu Sus Stamp Card

A digital loyalty stamp card for **Warung Bu Sus**, a small shop selling instant noodles and drinks. Customers keep the card on their phone; staff scan its QR code at the counter to add stamps.

**Live:** [warungbusus.vercel.app](https://warungbusus.vercel.app) · Staff dashboard: [warungbusus.vercel.app/staff](https://warungbusus.vercel.app/staff)

| Welcome | Customer card | Staff dashboard |
|---|---|---|
| ![Welcome screen](docs/welcome.png) | ![Customer card with QR](docs/customer-card.png) | ![Staff dashboard](docs/staff-dashboard.png) |

## The rules

- One stamp per order, up to 10.
- **5 stamps:** a free drink (once per card).
- **10 stamps:** free noodles + a snack, then the card restarts at 0.

## How it works

**Customers** (`/`) choose **Get a new card** (name + phone) or **I already have a card** (phone + 6-character card code). The card flips between the shop's front design and a stamp grid, and shows a QR code that stays the same for the life of the card. Stamps added at the counter appear on the customer's phone within 5 seconds.

**Staff** (`/staff`) log in once with a PIN, scan the customer's QR (or type the card code or phone number), and press **Add stamp**, **Give free drink** or **Give noodles + snack**. Reward buttons only turn on when the reward is earned.

## Security

The browser never reads or writes tables directly. Row Level Security is on with no policies, and the page can only call a handful of Postgres functions:

- Stamping and rewards check the staff PIN on the server. The PIN is stored as a bcrypt hash.
- 10 wrong PINs in 15 minutes pause all staff actions for 15 minutes.
- 5 wrong card codes for one phone number lock that number for 15 minutes.
- Reward rules (5 / 10 stamps, one drink per card) are enforced in the database, not the page, so they can't be skipped from the browser.
- Every stamp and reward is written to a `card_events` log with a timestamp.

The key in `config.js` is Supabase's publishable key, which is meant to be public.

## Built with

- Plain HTML, CSS and JavaScript, no build step
- [Supabase](https://supabase.com) (Postgres, RLS, `security definer` functions)
- [Vercel](https://vercel.com) static hosting
- [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) and [html5-qrcode](https://github.com/mebjas/html5-qrcode) for making and scanning QR codes

## Run your own

1. Create a Supabase project. In **SQL Editor**, run `supabase/migrations/0001_loyalty.sql`, then `0002_login_and_staff.sql`.
2. Set a staff PIN: `select private.set_staff_pin('your6digits');`
3. Copy `config.example.js` to `config.js` and fill in your project URL and publishable key.
4. Deploy the folder to any static host (Vercel, Netlify, GitHub Pages).
