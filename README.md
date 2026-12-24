# Jeremy's Kitchen Playbook

Kitchen management for Jeremy's at the Boathouse: daily checks, temperatures, cleaning, deliveries, recipes, rota, time off and signed-off records.

- `src/` the app. Run `node build.mjs` after changing it, then commit `public/` too.
- `public/` what gets hosted. Plain files, no server.
- `supabase/migrations/` the database and every rule about who can change what. Apply every file, including `20261224180000_phase2_eho.sql`.
- `supabase/functions/kitchen/` creates logins and sends phone alerts.
- `tests/` `db.sh` makes a throwaway Postgres, `rules.sql` attacks the rules, `e2e.py` runs the app as Tom, a member of staff and the kitchen computer.

## Setting up a new project

1. Run the migration, then `supabase/seed.sql`.
2. Set the owner (see the note in `seed.sql`). They get in once their email is confirmed.
3. Deploy the `kitchen` function. Turn off public sign-ups in Auth settings.
4. Put the project URL and publishable key in `src/config.js`, build, push.

Never commit a secret key, a password or anyone's email address.
