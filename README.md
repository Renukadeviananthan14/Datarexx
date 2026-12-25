# Data Quest: deploy guide

## 1. Supabase (cloud profiles)
1. Create a free project at supabase.com.
2. SQL Editor > New query > paste `supabase-setup.sql` > Run. It creates the `profiles` table with row-level security.
3. Project Settings > API: copy the **Project URL** and the **anon / publishable key**.
4. Open `app.js`, find `const SB={url:'',key:''};` near the profile section and paste both values. The anon key is public by design; the security comes from the row-level security rules. **Never put the service_role key in this app.**
5. Authentication settings: turn on **Confirm email**, set **Site URL** and **Redirect URLs** to your domain, set minimum password length to 8 or more, and turn on leaked-password protection and CAPTCHA if your plan offers them.

## 1b. Sign in with GitHub
1. In GitHub, open Settings > Developer settings > OAuth Apps and create a new OAuth App.
2. Set the callback URL to `https://YOUR_PROJECT_REF.supabase.co/auth/v1/callback`.
3. In Supabase Dashboard > Authentication > Providers, enable GitHub and enter the GitHub Client ID and Client Secret.
4. In Supabase Authentication > URL Configuration, add your deployed site URL to the allowed redirect URLs.
5. The login page offers **Continue with GitHub**. Email/password sign-in remains available.


## 2. Hosting
Upload this whole folder to **Cloudflare Pages**, **Netlify** or **Vercel**. They read `_headers` (Cloudflare Pages and Netlify) or `vercel.json` (Vercel) and send the security headers: strict Content-Security-Policy, HSTS, no framing, no sniffing, no referrer, locked-down browser features.
GitHub Pages cannot send custom headers. The page still has a Content-Security-Policy in its HTML, but framing protection is missing there.

## 3. Check
- Open your site, create an account, solve a problem, sign in on another device: progress should follow you.
- Run https://securityheaders.com on your URL.

## Notes
- No third-party scripts load at runtime: SQL, Python and Supabase libraries are in `vendor/`.
- The CSP allows `unsafe-eval` because the in-browser Python engine (Skulpt) compiles code with eval. Inline scripts are blocked.
- Update the files in `vendor/` yourself from time to time (see THIRD-PARTY-NOTICES.txt).

## 5. Interview library, subscriptions and admin panel
1. Run `supabase-setup.sql` first, then run the complete updated `admin-setup.sql` in the Supabase SQL Editor.
2. Create a normal account on the site. In Supabase SQL Editor, add that account as the first admin by running the final `INSERT INTO public.admins ...` statement in `admin-setup.sql` after replacing the email.
3. Sign out and sign back in. The profile menu will show **Admin panel**.
4. Admins can publish daily company interview questions with a company name, logo URL, track and publish date; review users; view subscriptions; grant a one-month subscription after verifying payment; and edit the monthly price and offer text.
5. The first 20 SQL coding questions and first 20 Python interview questions are free. Remaining coding questions require an active subscription.
6. The default subscription price is ₹10/month. This build does not include a payment gateway or automatic recurring billing. Collect payment through your chosen provider and use **Grant 1 month** only after verifying the payment. A payment provider integration is needed before accepting payments automatically.
