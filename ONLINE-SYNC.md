# Online sync for Twilight Sword Champions (proposal, not deployed)

The app is local-first. Everything is stored in the browser and works offline. Sync is an optional layer that stays switched off until you configure it.

## How the code is laid out

```
UI (sheet, wizard, campaign view, dialogs)
  │ changes S (the in-memory store), then calls touch(c) / touchCamp(k)
  ▼
model.js
  normalize() / normCampaign()   every byte from storage, imports and the server goes through these
  save()                         localStorage, debounced
  undo snapshots                 in memory, grouped per action
  Repo                           the only seam to the network
    Repo.changed(kind, obj)      → adapter.queue
    Repo.removed(kind, id)       → adapter.queueDelete
    Repo.rolled(c, entry)        → adapter.roll       (party feed)
    Repo.rpc(name, args)         → adapter.rpc        (Last Hope)
  ▼
online.js  (dormant)
  Online   auth: Google, Discord, email magic link (Supabase Auth, PKCE)
  Sync     outbox in localStorage → flush when online; pull on sign-in; realtime subscription
```

With no adapter attached (the default), `Repo` does nothing and the app never touches the network.

## Turning it on later

1. Create a Supabase project. Enable the Google and Discord providers and email sign-in. Add your GitHub Pages URL as a redirect URL.
2. Run `schema.sql` in the SQL editor.
3. In `twilight-sword-champions.html`, fill in the JSON block near the end of the file:
   `<script type="application/json" id="ts-online">{"url": "https://YOUR-PROJECT.supabase.co", "anonKey": "…", "providers": ["google","discord"]}</script>`
   That block isn't code, so editing it doesn't break the script fingerprint in the Content-Security-Policy.
4. Serve over https. Sync stays off on `file://`.

## Data and permissions

| Table | Who reads | Who writes |
|---|---|---|
| campaigns | members | the GM (owner). Players change shared values only through RPCs |
| campaign_members | you and your party | join with an invite code (`join_campaign`); leave yourself; the GM removes or promotes |
| characters | the owner and their party | the owner only |
| rolls | members | append-only; only as yourself, for your own Champion |
| profiles | you and people you play with | yourself |

Conflicts: newest `updated_at` wins, enforced by a trigger, so a stale device can't overwrite newer data. Ownership can't be changed by an update.

`test/rls_test.sql` checks 25 of these rules against Postgres 16 with a small stand-in for Supabase's `auth` schema (`test/supabase_shim.sql`).

## Known limits to decide on

- Timestamps come from each device's clock. A device with a badly wrong clock can lose or win conflicts it shouldn't.
- Last Hope's 1D4 is rolled on the player's device; the server only checks it's 1 to 4 and once per session. Move the roll into the RPC if your table wants it tamper-proof.
- Party members' Champions are read-only on other devices.
- Every campaign member can see the invite code. Rotate it with `rotate_invite` after someone leaves.
