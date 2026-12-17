# NEON SURVIVOR — setup

## Run offline
Open `index.html` in a browser. Nothing else needed.

Controls: WASD / arrows (or drag on touch), Space = EMP, P / Esc = pause, 1-3 = pick upgrade.
All daily resets are 00:00 UTC (05:45 Nepal time). Weekly seasons end Monday 00:00 UTC.

## Scenery images
No scenery images were attached, so the worlds use built-in procedural art.
Name your six images `cyber`, `inferno`, `frozen`, `jungle`, `void`, `celestial`
(.jpg/.png/.webp), put them beside `embed_images.py`, and run `python embed_images.py`.
Images under ~300 KB each keep the file quick to load.

## Enable online (Supabase)
1. Create a project at supabase.com.
2. SQL Editor: paste all of `schema.sql` and run it.
3. Authentication settings: enable **Anonymous sign-ins**.
4. Project settings / API: copy the Project URL and the **anon** (or publishable) key into
   `SUPABASE_URL` and `SUPABASE_ANON_KEY` near the top of `index.html`.
   Never put the `service_role` / secret key in the file.
5. Open the game. The menu should show **ONLINE**. Play a run, open the leaderboard, set your name.

The "secure backend functions" are the Postgres functions in `schema.sql`; no Edge Functions are needed.
Weekly rewards are paid the first time anyone opens the game after the week ends.

### Check before going public
- Two browsers show each other on the leaderboard.
- Claiming login / spin twice is refused.
- Turn on CAPTCHA and rate limits for anonymous sign-ins.

## Offline vs online
| Feature | Offline | Online |
|---|---|---|
| Gameplay, worlds, characters, skins, upgrades, stats | Yes | Yes |
| Login, spin, challenges, boss Gems | Yes (local, can be edited by the player) | Server-validated |
| Global + weekly leaderboard, weekly rewards, Champion Crown | No (local score list only) | Yes |

## Known limits
- The server rejects impossible scores but cannot replay a run, so a determined cheater can
  submit plausible fake ones. Stopping that needs a server-side game simulation.
- Coins and permanent upgrades are stored on the device (with a cloud backup); only Gems,
  Gem purchases, scores and rewards are server-authoritative.
- Anonymous accounts are tied to the browser. Clearing site data loses the account, and one
  person can create several. Add email login to fix both.
- Offline demo Gems and unlocks are not transferred to the online account.

## Playgama
Set `USE_PLAYGAMA = true` for a Playgama build. It loads the Bridge SDK and sends `game_ready`.
This hook has not been tested on Playgama; platform ads, cloud saves and Playgama leaderboards
are not wired in. Check their docs and test tool before submitting.
