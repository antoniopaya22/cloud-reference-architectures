-- Orders and their outbox live in the same database so that one transaction writes both.
-- Applied by migrate.py; every statement is idempotent.
CREATE TABLE IF NOT EXISTS orders (
    id           uuid PRIMARY KEY,
    customer_id  text        NOT NULL,
    amount_cents integer     NOT NULL CHECK (amount_cents > 0),
    currency     char(3)     NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS outbox (
    id            bigserial PRIMARY KEY,           -- publication order
    event_id      uuid        NOT NULL UNIQUE,     -- the envelope "id": consumers deduplicate on it
    event_type    text        NOT NULL,            -- e.g. order.created
    event_version integer     NOT NULL,            -- schema version of the payload
    aggregate_id  text        NOT NULL,            -- order ID: the per-entity ordering key
    payload       jsonb       NOT NULL,            -- the full envelope, published as is
    created_at    timestamptz NOT NULL DEFAULT now(),
    published_at  timestamptz                      -- NULL until the relay has sent it
);

-- The relay only ever looks for unpublished rows, oldest first.
CREATE INDEX IF NOT EXISTS outbox_unpublished ON outbox (id) WHERE published_at IS NULL;
