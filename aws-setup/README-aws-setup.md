# MA-acdamy shared content bucket — setup guide

What this sets up: one private S3 bucket where you, your developer, and marketing can upload photos/videos/contacts and pull them later for the website and Instagram. You're the only one who can delete anything; the other 3 can upload, download, and create folders.

## 1. Prerequisites

- AWS CLI installed and run once with `aws configure` (needs an account/IAM user with admin rights — this is only for the initial setup, not for daily use).
- `openssl` available (already on Mac/Linux; on Windows use WSL or Git Bash).

## 2. Edit the script

Open `setup-aws-content-bucket.sh` and change the top block:

- `BUCKET_NAME` — must be globally unique across *all* AWS accounts, not just yours. `ma-acdamy-content-2026` will likely be taken; add something distinctive (e.g. `ma-acdamy-content-<yourcompany>`).
- `AWS_REGION` — pick the region closest to your team (`us-east-1` is fine as a default).
- `ADMIN_USERNAME` — your IAM username.
- `EDITOR_USERNAMES` — the other 3 people's usernames.

## 3. Run it

```bash
chmod +x setup-aws-content-bucket.sh
./setup-aws-content-bucket.sh
```

It prints a console URL and a temporary password for each of the 4 users at the end. Copy those somewhere safe immediately — they're shown once.

## 4. Send each person their login

Share (privately, not in a group chat) their username, temp password, and this URL:
`https://<your-account-id>.signin.aws.amazon.com/console`

They'll be forced to set their own password on first login. Optional but recommended: turn on MFA for the admin account (Account → Security credentials → Assign MFA device).

## 5. How folders and uploads work

S3 doesn't have real folders — the console just lets you "Create folder," which is really uploading an empty object with a `/` in the name. Everyone in the editors group can do this (it uses the same permission as uploading a file). Suggested structure:

```
/videos/
/photos/
/contacts/
```

## 6. What each role can do

- **Admin (you):** upload, download, delete, and empty/restructure the bucket.
- **Developer & marketing (3 users):** upload, download, create folders. They cannot delete or overwrite-and-lose data permanently — versioning is on, so even an accidental overwrite keeps the old copy, which only you can permanently remove.

## 7. Sharing content outside these 4 people

The bucket is private by design (no public links), which is safer than a public bucket. To send a file to someone outside the team (an agency, a client), generate a temporary link instead of making anything public:

```bash
aws s3 presign s3://<bucket-name>/videos/example.mp4 --expires-in 3600
```

That link works for 1 hour (adjust `--expires-in`, in seconds) and then stops working.

## 8. Later: putting content on the website / Instagram

S3 is just storage — it won't auto-post anywhere. When you're ready to use a file, download it from the bucket (or generate a presign link) and upload it manually to your website or Instagram like any other file.

## Notes

- Re-running the script is safe — it skips anything that already exists instead of erroring out.
- If you ever need a 5th person, copy the pattern in the script's "editor users" loop rather than re-running the whole thing.
