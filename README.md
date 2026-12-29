# Clinic token and queue system


## 1. Supabase
1. Create a project (an India region if offered). Run `supabase/setup.sql` in the SQL Editor.
2. Authentication: turn off public sign-ups, then add the receptionist's email and password.
3. Run the commented `insert into staff` line at the end of the SQL. Use role `reception` for front-desk logins and `admin` for the owner.
4. Put the project URL and anon key at the top of the script in `public/index.html`.

## 2. GitHub and Vercel
1. Create a **private** GitHub repository. Choose "uploading an existing file", drag in everything inside the unzipped `clinic-queue` folder, and commit.
2. In Vercel: Add New > Project > import the repository. Framework preset "Other"; no build command. Deploy.
- Reception: `https://yourproject.vercel.app/`
- Patients: `https://yourproject.vercel.app/?c=demo`

Each commit to the main branch redeploys the site. Only `public/` is served.
Never commit the service_role key or messaging tokens. The anon key in `public/index.html` is meant to be public.

## 3. Messages (needed for WhatsApp and SMS)
1. WhatsApp Cloud API: a Meta Business account, a dedicated number and a permanent token. Get five utility templates approved: `queue_registered`, `queue_three_ahead`, `queue_twenty_min`, `queue_delay`, `queue_turn`. Each takes {{1}} name, {{2}} clinic, {{3}} token, {{4}} patients ahead, {{5}} tracking link.
2. SMS: MSG91 (or similar) with DLT registration of your sender ID and templates.
3. Deploy `supabase/functions/notify/index.ts` as the Edge Function `notify`, with JWT verification off (it checks its own secret).
4. Set secrets: `CRON_SECRET`, `APP_URL` (site address ending in `/`), `GRAPH_VERSION` (current version from Meta's docs), `WA_PHONE_ID`, `WA_TOKEN`, `MSG91_KEY`, `MSG91_REGISTERED`, `MSG91_THREE_AHEAD`, `MSG91_TWENTY_MIN`, `MSG91_DELAY`, `MSG91_TURN`.
5. In Supabase Cron, call the function every minute with the header `x-cron-secret`.

Meta and the SMS provider charge for messages. Check their current rates before pricing your product.

## 4. Test before showing a doctor
- Register two patients on two phones; try the same name and number twice.
- Call next; both tracking pages should update within seconds.
- Set the doctor to Delayed with a time; estimates should rise.
- Pause registration; the patient form should refuse.
- Add a second clinic and login; neither should see the other's patients.
- Check the `outbox` table for message status. `sent` means the provider accepted it, not that it was delivered.

## 5. Before selling
- Backups: check what your Supabase plan includes, and export regularly.
- Privacy: get the DPDP Act duties (notice, consent, retention, deletion) reviewed by a lawyer.
- New clinic: insert a row in `clinics`, a doctor and a staff link.
