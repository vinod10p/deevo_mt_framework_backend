/*
    dev3_20_integration_schema.sql
    Database: deevo_app_dev3 (reads deevo_app_dev2 on the same server)
    Requires: dev3_10 (ROOT + MAIN units), dev3_16 (deevo_app rights on auth)
    Design:   sql/business_unit_database_design.md (§4, §5.1, §8 step 4b)

    Creates the deevo_integration tables in dev3 with business units and copies the data from
    dev2: the flow schema (chat) and six auth.* tables (channels, customer maps, MCP server,
    integration API keys).

    Business unit per table (decided Dec 2, 2026):
      flow.conversation                  owned   -> a store; migrated rows -> MAIN
      flow.message                       owned   -> its conversation's store
      auth.tenant_mcp_server             shared  -> ROOT, one per tenant
      auth.tenant_whatsapp_channel,      owned   -> a store, one business number per store;
          tenant_sms_channel                        migrated rows -> MAIN
      auth.whatsapp_customer_map,        shared  -> ROOT (they map a phone to a customer,
          sms_customer_map                          and customers are at the root)
      auth.integration_api_key           shared  -> ROOT

    Changes against dev2 (read from deevo_app_dev2 sys.* on Dec 2, 2026):
      * business_unit_id NOT NULL after tenant_id, FK (business_unit_id, tenant_id)
        -> tenant.business_unit (id, tenant_id) on every table
      * flow.message points at its conversation with (conversation_id, business_unit_id,
        account_id): same store, same customer. flow.conversation gets the target key
        UQ_flow_conversation_id_bu_account
      * account_id FKs on flow.* become same-tenant: (account_id, tenant_id)
        -> tenant.tenant_account (id, tenant_id)
      * New checks: CK_flow_conversation_channel (portal / whatsapp / sms) and
        CK_flow_conversation_external_key (set for whatsapp / sms only)
      * Indexes listed by account lead with (tenant_id, business_unit_id, ...)
      * WhatsApp / SMS numbers are per store: UX_tenant_whatsapp_channel_store and
        UX_tenant_sms_channel_store (tenant_id, business_unit_id) replace the one-per-tenant
        keys, and the open-thread keys add business_unit_id (one open thread per store,
        customer and phone). The number itself stays unique: it finds tenant and store
      * Indexes that the deevo_integration sql files declare but dev2 lacks are created:
        UX_conversation_sms_thread, UX_tenant_sms_channel_number,
        UX_sms_customer_map_tenant_phone, IX_sms_customer_map_tenant_account
      * deevo_app gets schema-level rights on flow (auth has them since dev3_16)

    Unchanged on purpose: column types, checks, defaults, the one-per-tenant MCP server key,
    table names and the auth schema (the deevo_integration models name them).

    Only rows of tenants that exist in dev3 are copied; others are skipped and counted.

    Apply as the DDL/owner login with sqlcmd -I (filtered indexes need QUOTED_IDENTIFIER ON).
    Safe to rerun: tables are created once and rows are copied only when missing.
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'flow')
    EXEC (N'CREATE SCHEMA [flow] AUTHORIZATION [dbo]');
GO

/* =========================================================================
   1. flow.conversation  (owned: store)
      portal   -> channel 'portal', external_key NULL
      whatsapp -> channel 'whatsapp', external_key = customer E.164
      sms      -> channel 'sms', external_key = customer E.164
   ========================================================================= */
IF OBJECT_ID(N'flow.conversation', N'U') IS NULL
CREATE TABLE flow.conversation (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    account_id       varchar(26)   NOT NULL,
    title            nvarchar(255) NULL,
    status           varchar(20)   NOT NULL CONSTRAINT DF_flow_conversation_status     DEFAULT ('open'),
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_flow_conversation_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NOT NULL,
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_flow_conversation_updated_at DEFAULT (sysutcdatetime()),
    updated_by       varchar(26)   NOT NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    is_deleted       bit           NOT NULL CONSTRAINT DF_flow_conversation_is_deleted DEFAULT (0),
    row_version      rowversion    NOT NULL,
    channel          varchar(20)   NOT NULL CONSTRAINT DF_conversation_channel         DEFAULT ('portal'),
    external_key     nvarchar(64)  NULL,
    CONSTRAINT PK_flow_conversation PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_flow_conversation_id_bu_account UNIQUE (id, business_unit_id, account_id),
    CONSTRAINT CK_flow_conversation_status  CHECK (status IN ('open','closed')),
    CONSTRAINT CK_flow_conversation_channel CHECK (channel IN ('portal','whatsapp','sms')),
    CONSTRAINT CK_flow_conversation_external_key CHECK (
           (channel = 'portal' AND external_key IS NULL)
        OR (channel IN ('whatsapp','sms') AND external_key IS NOT NULL)),
    CONSTRAINT FK_flow_conversation_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_flow_conversation_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                  REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_flow_conversation_account_id    FOREIGN KEY (account_id, tenant_id)
                                                  REFERENCES tenant.tenant_account (id, tenant_id),
    CONSTRAINT FK_flow_conversation_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_flow_conversation_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_flow_conversation_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_flow_conversation_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_flow_conversation_tenant_account')
    CREATE INDEX IX_flow_conversation_tenant_account
        ON flow.conversation (tenant_id, business_unit_id, account_id, created_at)
        WHERE is_deleted = 0;

/* One open messaging thread per (tenant, store, customer, phone): each store has its own number */
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_conversation_whatsapp_thread')
    CREATE UNIQUE INDEX UX_conversation_whatsapp_thread
        ON flow.conversation (tenant_id, business_unit_id, account_id, external_key)
        WHERE channel = 'whatsapp' AND status = 'open' AND is_deleted = 0 AND external_key IS NOT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_conversation_sms_thread')
    CREATE UNIQUE INDEX UX_conversation_sms_thread
        ON flow.conversation (tenant_id, business_unit_id, account_id, external_key)
        WHERE channel = 'sms' AND status = 'open' AND is_deleted = 0 AND external_key IS NOT NULL;
GO

/* =========================================================================
   2. flow.message  (owned: its conversation's store; append-only)
   ========================================================================= */
IF OBJECT_ID(N'flow.message', N'U') IS NULL
CREATE TABLE flow.message (
    id               varchar(26)   NOT NULL,
    conversation_id  varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    account_id       varchar(26)   NOT NULL,
    role             varchar(20)   NOT NULL,
    content          nvarchar(max) NOT NULL,
    tool_name        varchar(100)  NULL,
    tool_payload     nvarchar(max) NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_flow_message_created_at DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_flow_message PRIMARY KEY CLUSTERED (id),
    CONSTRAINT CK_flow_message_role CHECK (role IN ('user','assistant','tool','tool_use')),
    CONSTRAINT FK_flow_message_tenant_id     FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_flow_message_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                             REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_flow_message_account_id    FOREIGN KEY (account_id, tenant_id)
                                             REFERENCES tenant.tenant_account (id, tenant_id),
    CONSTRAINT FK_flow_message_conversation  FOREIGN KEY (conversation_id, business_unit_id, account_id)
                                             REFERENCES flow.conversation (id, business_unit_id, account_id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_flow_message_conversation')
    CREATE INDEX IX_flow_message_conversation
        ON flow.message (conversation_id, tenant_id, created_at);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_flow_message_tenant_account')
    CREATE INDEX IX_flow_message_tenant_account
        ON flow.message (tenant_id, business_unit_id, account_id, created_at);
GO

/* =========================================================================
   3. auth.tenant_mcp_server  (shared: ROOT, one per tenant)
   ========================================================================= */
IF OBJECT_ID(N'auth.tenant_mcp_server', N'U') IS NULL
CREATE TABLE auth.tenant_mcp_server (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    mcp_url          nvarchar(500) NOT NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_tenant_mcp_server_is_active  DEFAULT (1),
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_tenant_mcp_server_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_tenant_mcp_server_updated_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NULL,
    updated_by       varchar(26)   NULL,
    CONSTRAINT PK_tenant_mcp_server PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_tenant_mcp_server_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_tenant_mcp_server_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                  REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_tenant_mcp_server_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_tenant_mcp_server_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_tenant_mcp_server_tenant_id')
    CREATE UNIQUE INDEX UX_tenant_mcp_server_tenant_id
        ON auth.tenant_mcp_server (tenant_id);
GO

/* =========================================================================
   4. auth.tenant_whatsapp_channel  (owned: a store, one number per store)
   ========================================================================= */
IF OBJECT_ID(N'auth.tenant_whatsapp_channel', N'U') IS NULL
CREATE TABLE auth.tenant_whatsapp_channel (
    id                     varchar(26)  NOT NULL,
    tenant_id              varchar(26)  NOT NULL,
    business_unit_id       varchar(26)  NOT NULL,
    twilio_whatsapp_number varchar(20)  NOT NULL,
    is_active              bit          NOT NULL CONSTRAINT DF_tenant_whatsapp_channel_is_active  DEFAULT (1),
    created_at             datetime2(3) NOT NULL CONSTRAINT DF_tenant_whatsapp_channel_created_at DEFAULT (sysutcdatetime()),
    updated_at             datetime2(3) NOT NULL CONSTRAINT DF_tenant_whatsapp_channel_updated_at DEFAULT (sysutcdatetime()),
    created_by             varchar(26)  NULL,
    updated_by             varchar(26)  NULL,
    CONSTRAINT PK_tenant_whatsapp_channel PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_tenant_whatsapp_channel_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_tenant_whatsapp_channel_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                        REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_tenant_whatsapp_channel_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_tenant_whatsapp_channel_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_tenant_whatsapp_channel_store')
    CREATE UNIQUE INDEX UX_tenant_whatsapp_channel_store
        ON auth.tenant_whatsapp_channel (tenant_id, business_unit_id);

/* Inbound Twilio "To" number -> tenant and store */
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_tenant_whatsapp_channel_number')
    CREATE UNIQUE INDEX UX_tenant_whatsapp_channel_number
        ON auth.tenant_whatsapp_channel (twilio_whatsapp_number);
GO

/* =========================================================================
   5. auth.tenant_sms_channel  (owned: a store, one number per store)
   ========================================================================= */
IF OBJECT_ID(N'auth.tenant_sms_channel', N'U') IS NULL
CREATE TABLE auth.tenant_sms_channel (
    id                varchar(26)  NOT NULL,
    tenant_id         varchar(26)  NOT NULL,
    business_unit_id  varchar(26)  NOT NULL,
    twilio_sms_number varchar(20)  NOT NULL,
    is_active         bit          NOT NULL CONSTRAINT DF_tenant_sms_channel_is_active  DEFAULT (1),
    created_at        datetime2(3) NOT NULL CONSTRAINT DF_tenant_sms_channel_created_at DEFAULT (sysutcdatetime()),
    updated_at        datetime2(3) NOT NULL CONSTRAINT DF_tenant_sms_channel_updated_at DEFAULT (sysutcdatetime()),
    created_by        varchar(26)  NULL,
    updated_by        varchar(26)  NULL,
    CONSTRAINT PK_tenant_sms_channel PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_tenant_sms_channel_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_tenant_sms_channel_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                   REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_tenant_sms_channel_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_tenant_sms_channel_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_tenant_sms_channel_store')
    CREATE UNIQUE INDEX UX_tenant_sms_channel_store
        ON auth.tenant_sms_channel (tenant_id, business_unit_id);

/* Inbound Twilio "To" number -> tenant and store */
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_tenant_sms_channel_number')
    CREATE UNIQUE INDEX UX_tenant_sms_channel_number
        ON auth.tenant_sms_channel (twilio_sms_number);
GO

/* =========================================================================
   6. auth.whatsapp_customer_map  (shared: ROOT)
      account_code -> tenant.tenant_account.account_code; no FK because that key is a
      filtered unique index (checked by deevo_integration, as in dev2).
   ========================================================================= */
IF OBJECT_ID(N'auth.whatsapp_customer_map', N'U') IS NULL
CREATE TABLE auth.whatsapp_customer_map (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    customer_phone   varchar(20)  NOT NULL,
    account_code     varchar(26)  NOT NULL,
    is_active        bit          NOT NULL CONSTRAINT DF_whatsapp_customer_map_is_active  DEFAULT (1),
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_whatsapp_customer_map_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_whatsapp_customer_map_updated_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)  NULL,
    updated_by       varchar(26)  NULL,
    CONSTRAINT PK_whatsapp_customer_map PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_whatsapp_customer_map_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_whatsapp_customer_map_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                      REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_whatsapp_customer_map_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_whatsapp_customer_map_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_whatsapp_customer_map_tenant_phone')
    CREATE UNIQUE INDEX UX_whatsapp_customer_map_tenant_phone
        ON auth.whatsapp_customer_map (tenant_id, customer_phone);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_whatsapp_customer_map_tenant_account')
    CREATE INDEX IX_whatsapp_customer_map_tenant_account
        ON auth.whatsapp_customer_map (tenant_id, account_code)
        INCLUDE (customer_phone, is_active);
GO

/* =========================================================================
   7. auth.sms_customer_map  (shared: ROOT; same rules as the WhatsApp map)
   ========================================================================= */
IF OBJECT_ID(N'auth.sms_customer_map', N'U') IS NULL
CREATE TABLE auth.sms_customer_map (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    customer_phone   varchar(20)  NOT NULL,
    account_code     varchar(26)  NOT NULL,
    is_active        bit          NOT NULL CONSTRAINT DF_sms_customer_map_is_active  DEFAULT (1),
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_sms_customer_map_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_sms_customer_map_updated_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)  NULL,
    updated_by       varchar(26)  NULL,
    CONSTRAINT PK_sms_customer_map PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_sms_customer_map_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_sms_customer_map_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                 REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_sms_customer_map_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_sms_customer_map_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_sms_customer_map_tenant_phone')
    CREATE UNIQUE INDEX UX_sms_customer_map_tenant_phone
        ON auth.sms_customer_map (tenant_id, customer_phone);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_sms_customer_map_tenant_account')
    CREATE INDEX IX_sms_customer_map_tenant_account
        ON auth.sms_customer_map (tenant_id, account_code)
        INCLUDE (customer_phone, is_active);
GO

/* =========================================================================
   8. auth.integration_api_key  (shared: ROOT)
      key_hash is the SHA-256 digest (mtf.shared.security.hash_token).
   ========================================================================= */
IF OBJECT_ID(N'auth.integration_api_key', N'U') IS NULL
CREATE TABLE auth.integration_api_key (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    name             nvarchar(100) NOT NULL,
    key_hash         binary(32)    NOT NULL,
    scopes           nvarchar(500) NOT NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_integration_api_key_is_active  DEFAULT (1),
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_integration_api_key_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_integration_api_key_updated_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NULL,
    updated_by       varchar(26)   NULL,
    revoked_at       datetime2(3)  NULL,
    revoked_by       varchar(26)   NULL,
    CONSTRAINT PK_integration_api_key PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_integration_api_key_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_integration_api_key_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                    REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_integration_api_key_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_integration_api_key_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_integration_api_key_revoked_by    FOREIGN KEY (revoked_by) REFERENCES auth.app_user (id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_integration_api_key_key_hash')
    CREATE UNIQUE INDEX UX_integration_api_key_key_hash
        ON auth.integration_api_key (key_hash);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_integration_api_key_tenant_active')
    CREATE INDEX IX_integration_api_key_tenant_active
        ON auth.integration_api_key (tenant_id, is_active)
        INCLUDE (name, scopes, created_at);
GO

/* =========================================================================
   9. App login rights (auth already granted by dev3_16)
   ========================================================================= */
IF DATABASE_PRINCIPAL_ID(N'deevo_app') IS NULL
    THROW 51200, N'Database user deevo_app does not exist.', 1;

GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::flow TO deevo_app;
GO

/* =========================================================================
   10. Copy data from dev2
       #unit: each dev3 tenant's live ROOT and MAIN store, looked up as in dev3_17.
       A tenant without both units is left out, and its rows are counted as skipped.
   ========================================================================= */
BEGIN TRANSACTION;

SELECT
    root.tenant_id,
    root.id AS root_id,
    main.id AS main_id
INTO #unit
FROM tenant.business_unit AS root
JOIN tenant.business_unit AS main
  ON main.tenant_id = root.tenant_id
 AND main.bu_type = 'store'
 AND main.code = 'MAIN'
 AND main.is_deleted = 0
WHERE root.bu_type = 'root'
  AND root.is_deleted = 0;

/* 10.1 conversation -> MAIN */
INSERT INTO flow.conversation (
    id, tenant_id, business_unit_id, account_id, title, status,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted,
    channel, external_key
)
SELECT
    s.id, s.tenant_id, u.main_id, s.account_id, s.title, s.status,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted,
    s.channel, s.external_key
FROM deevo_app_dev2.flow.conversation AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM flow.conversation AS d WHERE d.id = s.id);
PRINT CONCAT('conversation copied: ', @@ROWCOUNT);

/* 10.2 message -> its conversation's unit */
INSERT INTO flow.message (
    id, conversation_id, tenant_id, business_unit_id, account_id,
    role, content, tool_name, tool_payload, created_at
)
SELECT
    s.id, s.conversation_id, s.tenant_id, c.business_unit_id, s.account_id,
    s.role, s.content, s.tool_name, s.tool_payload, s.created_at
FROM deevo_app_dev2.flow.message AS s
JOIN flow.conversation AS c ON c.id = s.conversation_id AND c.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM flow.message AS d WHERE d.id = s.id);
PRINT CONCAT('message copied: ', @@ROWCOUNT);

/* 10.3 MCP server -> ROOT */
INSERT INTO auth.tenant_mcp_server (
    id, tenant_id, business_unit_id, mcp_url, is_active, created_at, updated_at, created_by, updated_by
)
SELECT s.id, s.tenant_id, u.root_id, s.mcp_url, s.is_active, s.created_at, s.updated_at, s.created_by, s.updated_by
FROM deevo_app_dev2.auth.tenant_mcp_server AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM auth.tenant_mcp_server AS d WHERE d.id = s.id);
PRINT CONCAT('tenant_mcp_server copied: ', @@ROWCOUNT);

/* 10.4 WhatsApp / SMS channels -> MAIN */

INSERT INTO auth.tenant_whatsapp_channel (
    id, tenant_id, business_unit_id, twilio_whatsapp_number, is_active, created_at, updated_at, created_by, updated_by
)
SELECT s.id, s.tenant_id, u.main_id, s.twilio_whatsapp_number, s.is_active, s.created_at, s.updated_at, s.created_by, s.updated_by
FROM deevo_app_dev2.auth.tenant_whatsapp_channel AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM auth.tenant_whatsapp_channel AS d WHERE d.id = s.id);
PRINT CONCAT('tenant_whatsapp_channel copied: ', @@ROWCOUNT);

INSERT INTO auth.tenant_sms_channel (
    id, tenant_id, business_unit_id, twilio_sms_number, is_active, created_at, updated_at, created_by, updated_by
)
SELECT s.id, s.tenant_id, u.main_id, s.twilio_sms_number, s.is_active, s.created_at, s.updated_at, s.created_by, s.updated_by
FROM deevo_app_dev2.auth.tenant_sms_channel AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM auth.tenant_sms_channel AS d WHERE d.id = s.id);
PRINT CONCAT('tenant_sms_channel copied: ', @@ROWCOUNT);

/* 10.5 customer maps and API keys -> ROOT */

INSERT INTO auth.whatsapp_customer_map (
    id, tenant_id, business_unit_id, customer_phone, account_code, is_active, created_at, updated_at, created_by, updated_by
)
SELECT s.id, s.tenant_id, u.root_id, s.customer_phone, s.account_code, s.is_active, s.created_at, s.updated_at, s.created_by, s.updated_by
FROM deevo_app_dev2.auth.whatsapp_customer_map AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM auth.whatsapp_customer_map AS d WHERE d.id = s.id);
PRINT CONCAT('whatsapp_customer_map copied: ', @@ROWCOUNT);

INSERT INTO auth.sms_customer_map (
    id, tenant_id, business_unit_id, customer_phone, account_code, is_active, created_at, updated_at, created_by, updated_by
)
SELECT s.id, s.tenant_id, u.root_id, s.customer_phone, s.account_code, s.is_active, s.created_at, s.updated_at, s.created_by, s.updated_by
FROM deevo_app_dev2.auth.sms_customer_map AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM auth.sms_customer_map AS d WHERE d.id = s.id);
PRINT CONCAT('sms_customer_map copied: ', @@ROWCOUNT);

INSERT INTO auth.integration_api_key (
    id, tenant_id, business_unit_id, name, key_hash, scopes, is_active,
    created_at, updated_at, created_by, updated_by, revoked_at, revoked_by
)
SELECT
    s.id, s.tenant_id, u.root_id, s.name, s.key_hash, s.scopes, s.is_active,
    s.created_at, s.updated_at, s.created_by, s.updated_by, s.revoked_at, s.revoked_by
FROM deevo_app_dev2.auth.integration_api_key AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM auth.integration_api_key AS d WHERE d.id = s.id);
PRINT CONCAT('integration_api_key copied: ', @@ROWCOUNT);

/* =========================================================================
   11. Validation: every dev2 row of a dev3 tenant is here; report skipped rows
   ========================================================================= */
SELECT
    src.table_name,
    src.dev2_rows,
    src.dev2_rows - src.skipped AS expected,
    dst.dev3_rows,
    src.skipped AS skipped_tenant_not_in_dev3
INTO #check
FROM (
              SELECT 'conversation' AS table_name, COUNT(*) AS dev2_rows, COUNT(*) - COUNT(u.tenant_id) AS skipped FROM deevo_app_dev2.flow.conversation s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'message',                 COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.flow.message                 s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'tenant_mcp_server',       COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.auth.tenant_mcp_server       s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'tenant_whatsapp_channel', COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.auth.tenant_whatsapp_channel s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'tenant_sms_channel',      COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.auth.tenant_sms_channel      s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'whatsapp_customer_map',   COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.auth.whatsapp_customer_map   s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'sms_customer_map',        COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.auth.sms_customer_map        s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'integration_api_key',     COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.auth.integration_api_key     s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
) AS src
JOIN (
              SELECT 'conversation' AS table_name, COUNT(*) AS dev3_rows FROM flow.conversation
    UNION ALL SELECT 'message',                 COUNT(*) FROM flow.message
    UNION ALL SELECT 'tenant_mcp_server',       COUNT(*) FROM auth.tenant_mcp_server
    UNION ALL SELECT 'tenant_whatsapp_channel', COUNT(*) FROM auth.tenant_whatsapp_channel
    UNION ALL SELECT 'tenant_sms_channel',      COUNT(*) FROM auth.tenant_sms_channel
    UNION ALL SELECT 'whatsapp_customer_map',   COUNT(*) FROM auth.whatsapp_customer_map
    UNION ALL SELECT 'sms_customer_map',        COUNT(*) FROM auth.sms_customer_map
    UNION ALL SELECT 'integration_api_key',     COUNT(*) FROM auth.integration_api_key
) AS dst ON dst.table_name = src.table_name;

SELECT * FROM #check ORDER BY table_name;

IF EXISTS (SELECT 1 FROM #check WHERE dev3_rows <> expected)
    THROW 51201, N'deevo_integration row counts differ from dev2 (see the table above). Nothing was committed.', 1;

/* Conversations per store, for the record */
SELECT t.subdomain, b.code AS business_unit, c.channel, COUNT(*) AS conversations
FROM flow.conversation AS c
JOIN tenant.tenant AS t ON t.id = c.tenant_id
JOIN tenant.business_unit AS b ON b.id = c.business_unit_id
GROUP BY t.subdomain, b.code, c.channel
ORDER BY t.subdomain, b.code, c.channel;

COMMIT TRANSACTION;
GO

/*
    Undo (dev3 only; dev2 is untouched):
        DROP TABLE flow.message, flow.conversation;
        DROP SCHEMA flow;
        DROP TABLE auth.integration_api_key, auth.sms_customer_map, auth.whatsapp_customer_map,
                   auth.tenant_sms_channel, auth.tenant_whatsapp_channel, auth.tenant_mcp_server;
*/
