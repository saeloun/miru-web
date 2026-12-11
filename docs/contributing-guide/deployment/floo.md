# Deploying Miru on Floo

[Floo](https://getfloo.com) is a platform for building and running production
web apps with your agent: hosting, managed Postgres, auth, scheduled jobs and
storage, managed through MCP and an API. Miru can run on Floo with the same
shape as the [Render Blueprint](render.md):

- one web service
- one worker service
- one managed Postgres database
- one Redis instance (see [Redis](#redis) below)

There is no Floo-specific config file to add to this repo. Your agent creates
the app, provisions Postgres, sets the environment variables and deploys,
using the existing `Dockerfile` at the root of the repo and the environment
variable list from [`render.yaml`](../../../../render.yaml).

## Connect your agent to Floo

Add the Floo MCP server to your agent's MCP configuration, with your Floo API
key in the `FLOO_KEY` environment variable:

```json
{
  "mcpServers": {
    "floo": {
      "url": "https://api.getfloo.com/mcp",
      "headers": {
        "Authorization": "Bearer ${FLOO_KEY}"
      }
    }
  }
}
```

See the [Floo MCP docs](https://getfloo.com/docs/guides/mcp) for setup
details and the full tool list. Then ask your agent to deploy this repo to
Floo as two services sharing one environment, as described below.

## Services to create

- `miru-web`: web service built from `./Dockerfile`, health check path
  `/health`
- `miru-worker`: worker service built from the same `./Dockerfile`, running
  `bundle exec rake solid_queue:start`
- `miru-db`: managed Postgres database, exposed to both services as
  `DATABASE_URL`

## Required environment variables

Set these on both services. They are the same variables the Render Blueprint
collects in its `miru-shared` group, plus the per-service secrets:

- `SECRET_KEY_BASE`
- `DATABASE_URL` (from the managed Postgres database)
- `REDIS_URL` (see [Redis](#redis) below)
- `APP_BASE_URL`
- `DEFAULT_MAILER_SENDER`
- `DEFAULT_FROM_EMAIL`
- `REPLY_TO_EMAIL`
- `EMAIL_DELIVERY_METHOD`
- `POSTMARK_API_TOKEN`
- `SENTRY_DSN`
- `STRIPE_SECRET_KEY`
- `STRIPE_PUBLISHABLE_KEY`
- `STRIPE_WEBHOOK_ENDPOINT_SECRET`
- `STRIPE_SUBSCRIPTION_PRICE_ID`
- `STRIPE_MONTHLY_PRICE_ID`
- `STRIPE_YEARLY_PRICE_ID`
- `STRIPE_PLAN_PAGE_URL`
- `MSG91_AUTH_KEY`
- `MSG91_TOKEN_AUTH`
- `MSG91_WIDGET_ID`
- `GOOGLE_OAUTH_CLIENT_ID`
- `GOOGLE_OAUTH_CLIENT_SECRET`
- `GOOGLE_CLIENT_ID`
- `GOOGLE_CLIENT_SECRET`
- `CLOUDFLARE_R2_ACCESS_KEY_ID`
- `CLOUDFLARE_R2_SECRET_ACCESS_KEY`
- `CLOUDFLARE_R2_BUCKET_NAME`
- `CLOUDFLARE_R2_ENDPOINT`
- `CLOUDFLARE_R2_REGION`

And the fixed production values from `render.yaml`:

- `RAILS_ENV=production`
- `NODE_ENV=production`
- `RAILS_SERVE_STATIC_FILES=true`
- `RAILS_LOG_TO_STDOUT=true`
- `WEB_CONCURRENCY=2`
- `RAILS_MAX_THREADS=5`

Set `APP_BASE_URL` to your Floo hostname first, then to your custom domain
when DNS is ready. The optional `DATABASE_BACKUP_*` variables from
`render.yaml` work the same way if you want scheduled database backups to
Cloudflare R2.

## Redis

The Render Blueprint provisions a Render Key Value instance for `REDIS_URL`.
Floo does not bundle a Redis service, so point `REDIS_URL` at a Redis
instance you run or buy elsewhere, reachable from both the web and worker
services.

## Custom domain

For production:

1. Add your domain (for example `app.example.com`) as a custom domain on the
   Floo web service.
2. Point DNS at the Floo web service.
3. Update `APP_BASE_URL` to the custom domain and redeploy.
4. Verify `https://<your-domain>/health`.
5. Verify email/password login.
6. Verify Google OAuth after the callback host changes to the custom domain.

## Worker

The worker runs:

```bash
bundle exec rake solid_queue:start
```

Make sure the worker has the same shared app secrets as the web service.

## Verification after deploy

Run these checks before cutover:

1. `https://<your-domain>/health`
2. log in with a real owner account
3. verify one worker-backed action
4. verify one mailer flow
5. check Sentry for new unresolved errors
