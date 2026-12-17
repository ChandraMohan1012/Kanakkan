# Kanakkan CFO model storage

The FastAPI server and the daily trainer can share a private Supabase Storage bucket named `ai-models`. Each authenticated user has one encrypted file at `users/<user-id>/current.enc`. The file holds the model and its scorecard together. A training result with insufficient data replaces the previous bundle with a scorecard only.

## Activate on InstaBox and GitHub

1. Use Python 3.12 on InstaBox. From the repository's `kanakkan_model` directory, install the updated dependencies with `python -m pip install -r requirements.txt`. Keep the same requirements on the runner and the server.
2. Generate one Fernet key on a trusted private terminal using the command below. Save it in a password manager. Use the same value on both systems. Do not post it in chat or commit it.

   ```sh
   python -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())"
   ```

3. Set the following environment variables for the InstaBox backend process, using its private environment or a restricted, untracked `.env` file. Set the matching repository secrets under GitHub Settings → Secrets and variables → Actions before pushing the workflow.

   | Variable | InstaBox | GitHub Actions |
   | --- | --- | --- |
   | CFO_MODEL_STORAGE | supabase | Already configured in workflow |
   | CFO_STORAGE_SECRET_KEY | Server-only Supabase secret API key | Same project, server-only key |
   | CFO_MODEL_KEY | Generated Fernet key | Same Fernet key |
   | SUPABASE_URL | Project HTTPS URL | Same URL |
   | SUPABASE_ANON_KEY | Publishable key for user authentication | Same publishable key |
   | SUPABASE_EMAIL and SUPABASE_PASSWORD | Leave unset on the shared server | Existing training account credentials |
   | ALLOW_ENV_CREDS | false | Unneeded |

   The storage key is privileged. Keep both secrets out of Flutter, browser code, logs and untrusted workflows. Only trusted backend code may publish serialized models. Use separate server keys for the two environments when possible. Restrict who can modify the deployment workflow.

4. From `kanakkan_model`, run `python model_store.py`. It creates the private bucket if missing and refuses a public bucket. Review existing Storage policies for overly broad access. No public URLs or client write policies are required. Restart the FastAPI service with the updated code and environment.
5. Once the changes are on GitHub, manually run **Daily Kanakkan CFO Model Retrain**. The workflow initializes storage and trains only the account configured in its secrets. Other users publish their own bundles through authenticated training. Existing local files are not automatically uploaded. Retrain each account to populate cloud storage.
6. Verify the encrypted file appears in Storage. Sign into the CFO dashboard as the training account and use prediction without clicking Sync & Train. Verify the same prediction still works after starting a fresh backend with an empty cache. A first prediction requires a trained model.

## Operational limits

- The cache is encrypted in cloud mode and refreshed on demand after 60 seconds. A failed verification or unavailable storage after expiry blocks loading. The backend never falls back to unsigned local files in cloud mode.
- A single latest object is retained per user. Concurrent publishers can replace one another. The last successful upload wins. This does not provide historical backups or a distributed training lock.
- Keep the encryption key private and backed up. Changing it requires republishing all models. Remove cloud objects and local caches when deleting an account. Review prior GitHub artifacts and workflow logs for historical model or scorecard data.
- Local mode remains available when `CFO_MODEL_STORAGE=local`. Its legacy model and scorecard files are unencrypted and must be kept on trusted storage.

## Offline verification

From the Flutter directory, run `uv run --no-project --with-requirements ../kanakkan_model/requirements.txt python test/model_storage.py`. This exercises separate runner and server caches, prediction, expiry, rejected files, public bucket rejection and invalidation of stale models with a simulated storage service.
