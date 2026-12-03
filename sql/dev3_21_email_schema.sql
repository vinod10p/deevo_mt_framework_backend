/*
    dev3_21_email_schema.sql
    Database: deevo_app_dev3 (reads deevo_app_dev2 on the same server)
    Requires: dev3_10 (ROOT + MAIN units), dev3_16 (deevo_app rights on auth)
    Design:   sql/business_unit_database_design.md (§4, §5.1, §8 step 4b)

    Creates the email schema (mailbox sync: mtf mailbox admin and the deevoemail worker) in
    dev3 with business units and copies the data from dev2.

    Business unit per table (decided Dec 2, 2026):
      email.mailbox                      owned   -> a store; migrated rows -> MAIN
      email.mailbox_credential, folder,  owned   -> their mailbox's store
          message, sync_state
      email.recipient, attachment        owned   -> their message's store
      email.address                      shared  -> ROOT (the tenant's address book)

    Changes against dev2 (read from deevo_app_dev2 sys.* on Dec 2, 2026):
      * business_unit_id NOT NULL after tenant_id, FK (business_unit_id, tenant_id)
        -> tenant.business_unit (id, tenant_id) on every table
      * Children point at their parent with the store as well, so they cannot leave it:
        (mailbox_id, business_unit_id) -> email.mailbox (id, business_unit_id) from
        mailbox_credential, folder, message, sync_state;
        (message_id, business_unit_id) -> email.message (id, business_unit_id) from
        recipient, attachment. Targets: UQ_email_mailbox_id_bu, UQ_email_message_id_bu
      * Tenant-wide list indexes lead with (tenant_id, business_unit_id, ...):
        IX_email_mailbox_tenant_active, IX_email_message_tenant_active_received
      * Dropped: IX_email_mailbox_credential_mailbox_active2 (same keys and filter as
        IX_email_mailbox_credential_mailbox_active)
      * deevo_app gets schema-level rights on email

    Unchanged on purpose: column types and order, computed normalized_email, checks, defaults,
    row_version, the other unique keys and indexes (a mailbox address is still unique per
    tenant), the updated_at triggers, and table names (mtf and deevoemail models name them).
    Folder and address references stay single-column: a folder is found through its mailbox,
    and addresses are shared.

    Only rows of tenants that exist in dev3 are copied; others are skipped and counted.
    created_by / updated_by / deleted_by that name a dev2 user missing from dev3 (dev3 has only
    the users that were migrated) become the system user 01HYSTEM00000000000000000.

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

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'email')
    EXEC (N'CREATE SCHEMA [email] AUTHORIZATION [dbo]');
GO

/* =========================================================================
   1. email.mailbox  (owned: a store)
   ========================================================================= */
IF OBJECT_ID(N'email.mailbox', N'U') IS NULL
CREATE TABLE email.mailbox (
    id               varchar(26)    NOT NULL,
    tenant_id        varchar(26)    NOT NULL,
    business_unit_id varchar(26)    NOT NULL,
    email_address    nvarchar(255)  NOT NULL,
    normalized_email AS (lower(ltrim(rtrim([email_address])))) PERSISTED,
    display_name     nvarchar(255)  NULL,
    provider         varchar(30)    NOT NULL CONSTRAINT DF_email_mailbox_provider     DEFAULT ('microsoft_graph'),
    graph_user_id    nvarchar(255)  NULL,
    mailbox_type     varchar(20)    NOT NULL CONSTRAINT DF_email_mailbox_type         DEFAULT ('user'),
    is_sync_enabled  bit            NOT NULL CONSTRAINT DF_email_mailbox_sync_enabled DEFAULT ((1)),
    trans_flag       char(1)        NOT NULL CONSTRAINT DF_email_mailbox_trans_flag   DEFAULT ('A'),
    is_active        bit            NOT NULL CONSTRAINT DF_email_mailbox_is_active    DEFAULT ((1)),
    is_deleted       bit            NOT NULL CONSTRAINT DF_email_mailbox_is_deleted   DEFAULT ((0)),
    row_version      rowversion     NOT NULL,
    created_at       datetime2(3)   NOT NULL CONSTRAINT DF_email_mailbox_created_at   DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)   NOT NULL CONSTRAINT DF_email_mailbox_updated_at   DEFAULT (sysutcdatetime()),
    deleted_at       datetime2(3)   NULL,
    created_by       varchar(26)    NOT NULL,
    updated_by       varchar(26)    NOT NULL,
    deleted_by       varchar(26)    NULL,
    CONSTRAINT PK_email_mailbox PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_email_mailbox_tenant_email UNIQUE (tenant_id, normalized_email),
    CONSTRAINT UQ_email_mailbox_id_bu        UNIQUE (id, business_unit_id),
    CONSTRAINT FK_email_mailbox_tenant        FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_mailbox_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                              REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_mailbox_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_mailbox_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_mailbox_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_mailbox_deleted    CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_mailbox_provider   CHECK ([provider] = 'microsoft_graph'),
    CONSTRAINT CK_email_mailbox_trans_flag CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A'),
    CONSTRAINT CK_email_mailbox_type       CHECK ([mailbox_type] = 'group' OR [mailbox_type] = 'shared' OR [mailbox_type] = 'user')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_mailbox_tenant_active')
    CREATE INDEX IX_email_mailbox_tenant_active
        ON email.mailbox (tenant_id, business_unit_id, is_active)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   2. email.mailbox_credential  (owned: its mailbox's store)
   ========================================================================= */
IF OBJECT_ID(N'email.mailbox_credential', N'U') IS NULL
CREATE TABLE email.mailbox_credential (
    id                       varchar(26)    NOT NULL,
    tenant_id                varchar(26)    NOT NULL,
    business_unit_id         varchar(26)    NOT NULL,
    mailbox_id               varchar(26)    NOT NULL,
    provider                 varchar(30)    NOT NULL CONSTRAINT DF_email_mailbox_credential_provider   DEFAULT ('microsoft_graph'),
    azure_tenant_id          nvarchar(255)  NULL,
    auth_mode                varchar(20)    NOT NULL CONSTRAINT DF_email_mailbox_credential_auth_mode  DEFAULT ('application'),
    credential_ref           nvarchar(500)  NOT NULL,
    credential_status        varchar(20)    NOT NULL CONSTRAINT DF_email_mailbox_credential_status     DEFAULT ('pending'),
    access_token_expires_at  datetime2(3)   NULL,
    refresh_token_expires_at datetime2(3)   NULL,
    last_refreshed_at        datetime2(3)   NULL,
    consented_at             datetime2(3)   NULL,
    last_error               nvarchar(max)  NULL,
    last_error_at            datetime2(3)   NULL,
    trans_flag               char(1)        NOT NULL CONSTRAINT DF_email_mailbox_credential_trans_flag DEFAULT ('A'),
    is_active                bit            NOT NULL CONSTRAINT DF_email_mailbox_credential_is_active  DEFAULT ((1)),
    is_deleted               bit            NOT NULL CONSTRAINT DF_email_mailbox_credential_is_deleted DEFAULT ((0)),
    row_version              rowversion     NOT NULL,
    created_at               datetime2(3)   NOT NULL CONSTRAINT DF_email_mailbox_credential_created_at DEFAULT (sysutcdatetime()),
    updated_at               datetime2(3)   NOT NULL CONSTRAINT DF_email_mailbox_credential_updated_at DEFAULT (sysutcdatetime()),
    deleted_at               datetime2(3)   NULL,
    created_by               varchar(26)    NOT NULL,
    updated_by               varchar(26)    NOT NULL,
    deleted_by               varchar(26)    NULL,
    access_token             nvarchar(max)  NULL,
    refresh_token            nvarchar(max)  NULL,
    CONSTRAINT PK_email_mailbox_credential PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_email_mailbox_credential_active UNIQUE (tenant_id, mailbox_id, provider, auth_mode),
    CONSTRAINT FK_email_mailbox_credential_tenant        FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_mailbox_credential_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                         REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_mailbox_credential_mailbox       FOREIGN KEY (mailbox_id, business_unit_id)
                                                         REFERENCES email.mailbox (id, business_unit_id),
    CONSTRAINT FK_email_mailbox_credential_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_mailbox_credential_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_mailbox_credential_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_mailbox_credential_auth_mode  CHECK ([auth_mode] = 'application' OR [auth_mode] = 'delegated'),
    CONSTRAINT CK_email_mailbox_credential_deleted    CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_mailbox_credential_provider   CHECK ([provider] = 'microsoft_graph'),
    CONSTRAINT CK_email_mailbox_credential_status     CHECK ([credential_status] = 'failed' OR [credential_status] = 'revoked' OR [credential_status] = 'expired' OR [credential_status] = 'active' OR [credential_status] = 'pending'),
    CONSTRAINT CK_email_mailbox_credential_trans_flag CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_mailbox_credential_mailbox_active')
    CREATE INDEX IX_email_mailbox_credential_mailbox_active
        ON email.mailbox_credential (mailbox_id, credential_status)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   3. email.address  (shared: ROOT, the tenant's address book)
   ========================================================================= */
IF OBJECT_ID(N'email.address', N'U') IS NULL
CREATE TABLE email.address (
    id               varchar(26)    NOT NULL,
    tenant_id        varchar(26)    NOT NULL,
    business_unit_id varchar(26)    NOT NULL,
    email_address    nvarchar(255)  NOT NULL,
    normalized_email AS (lower(ltrim(rtrim([email_address])))) PERSISTED,
    display_name     nvarchar(255)  NULL,
    domain           nvarchar(255)  NULL,
    first_seen_at    datetime2(3)   NULL,
    last_seen_at     datetime2(3)   NULL,
    trans_flag       char(1)        NOT NULL CONSTRAINT DF_email_address_trans_flag DEFAULT ('A'),
    is_active        bit            NOT NULL CONSTRAINT DF_email_address_is_active  DEFAULT ((1)),
    is_deleted       bit            NOT NULL CONSTRAINT DF_email_address_is_deleted DEFAULT ((0)),
    row_version      rowversion     NOT NULL,
    created_at       datetime2(3)   NOT NULL CONSTRAINT DF_email_address_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)   NOT NULL CONSTRAINT DF_email_address_updated_at DEFAULT (sysutcdatetime()),
    deleted_at       datetime2(3)   NULL,
    created_by       varchar(26)    NOT NULL,
    updated_by       varchar(26)    NOT NULL,
    deleted_by       varchar(26)    NULL,
    CONSTRAINT PK_email_address PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_email_address_tenant_email UNIQUE (tenant_id, normalized_email),
    CONSTRAINT FK_email_address_tenant        FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_address_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                              REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_address_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_address_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_address_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_address_deleted    CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_address_trans_flag CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_address_tenant_domain')
    CREATE INDEX IX_email_address_tenant_domain
        ON email.address (tenant_id, domain)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   4. email.folder  (owned: its mailbox's store)
   ========================================================================= */
IF OBJECT_ID(N'email.folder', N'U') IS NULL
CREATE TABLE email.folder (
    id                     varchar(26)    NOT NULL,
    tenant_id              varchar(26)    NOT NULL,
    business_unit_id       varchar(26)    NOT NULL,
    mailbox_id             varchar(26)    NOT NULL,
    graph_folder_id        nvarchar(255)  NOT NULL,
    graph_parent_folder_id nvarchar(255)  NULL,
    parent_folder_id       varchar(26)    NULL,
    folder_name            nvarchar(255)  NOT NULL,
    child_folder_count     int            NOT NULL CONSTRAINT DF_email_folder_child_count  DEFAULT ((0)),
    total_item_count       int            NOT NULL CONSTRAINT DF_email_folder_total_count  DEFAULT ((0)),
    unread_item_count      int            NOT NULL CONSTRAINT DF_email_folder_unread_count DEFAULT ((0)),
    is_hidden              bit            NOT NULL CONSTRAINT DF_email_folder_is_hidden    DEFAULT ((0)),
    synced_at              datetime2(3)   NULL,
    graph_removed_at       datetime2(3)   NULL,
    trans_flag             char(1)        NOT NULL CONSTRAINT DF_email_folder_trans_flag   DEFAULT ('A'),
    is_active              bit            NOT NULL CONSTRAINT DF_email_folder_is_active    DEFAULT ((1)),
    is_deleted             bit            NOT NULL CONSTRAINT DF_email_folder_is_deleted   DEFAULT ((0)),
    row_version            rowversion     NOT NULL,
    created_at             datetime2(3)   NOT NULL CONSTRAINT DF_email_folder_created_at   DEFAULT (sysutcdatetime()),
    updated_at             datetime2(3)   NOT NULL CONSTRAINT DF_email_folder_updated_at   DEFAULT (sysutcdatetime()),
    deleted_at             datetime2(3)   NULL,
    created_by             varchar(26)    NOT NULL,
    updated_by             varchar(26)    NOT NULL,
    deleted_by             varchar(26)    NULL,
    CONSTRAINT PK_email_folder PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_email_folder_tenant_mailbox_graph UNIQUE (tenant_id, mailbox_id, graph_folder_id),
    CONSTRAINT FK_email_folder_tenant        FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_folder_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                             REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_folder_mailbox       FOREIGN KEY (mailbox_id, business_unit_id)
                                             REFERENCES email.mailbox (id, business_unit_id),
    CONSTRAINT FK_email_folder_parent        FOREIGN KEY (parent_folder_id) REFERENCES email.folder (id),
    CONSTRAINT FK_email_folder_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_folder_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_folder_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_folder_deleted    CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_folder_trans_flag CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_folder_parent')
    CREATE INDEX IX_email_folder_parent
        ON email.folder (parent_folder_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_folder_tenant_mailbox_name')
    CREATE INDEX IX_email_folder_tenant_mailbox_name
        ON email.folder (tenant_id, mailbox_id, folder_name)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   5. email.message  (owned: its mailbox's store)
   ========================================================================= */
IF OBJECT_ID(N'email.message', N'U') IS NULL
CREATE TABLE email.message (
    id                       varchar(26)    NOT NULL,
    tenant_id                varchar(26)    NOT NULL,
    business_unit_id         varchar(26)    NOT NULL,
    mailbox_id               varchar(26)    NOT NULL,
    folder_id                varchar(26)    NOT NULL,
    graph_message_id         nvarchar(500)  NOT NULL,
    graph_id_type            varchar(20)    NOT NULL CONSTRAINT DF_email_message_graph_id_type   DEFAULT ('immutable'),
    graph_conversation_id    nvarchar(500)  NULL,
    graph_conversation_index nvarchar(1000) NULL,
    graph_change_key         nvarchar(255)  NULL,
    graph_parent_folder_id   nvarchar(255)  NULL,
    from_address_id          varchar(26)    NULL,
    sender_address_id        varchar(26)    NULL,
    subject                  nvarchar(998)  NULL,
    body_preview             nvarchar(500)  NULL,
    body_text                nvarchar(max)  NULL,
    body_html                nvarchar(max)  NULL,
    raw_json                 nvarchar(max)  NULL,
    internet_message_id      nvarchar(500)  NULL,
    received_at              datetime2(3)   NULL,
    sent_at                  datetime2(3)   NULL,
    last_modified_at         datetime2(3)   NULL,
    synced_at                datetime2(3)   NULL,
    graph_removed_at         datetime2(3)   NULL,
    is_read                  bit            NOT NULL CONSTRAINT DF_email_message_is_read         DEFAULT ((0)),
    is_draft                 bit            NOT NULL CONSTRAINT DF_email_message_is_draft        DEFAULT ((0)),
    has_attachments          bit            NOT NULL CONSTRAINT DF_email_message_has_attachments DEFAULT ((0)),
    importance               varchar(10)    NULL,
    inference_classification varchar(20)    NULL,
    flag_status              varchar(20)    NULL,
    categories_json          nvarchar(max)  NULL,
    web_link                 nvarchar(1000) NULL,
    trans_flag               char(1)        NOT NULL CONSTRAINT DF_email_message_trans_flag      DEFAULT ('A'),
    is_active                bit            NOT NULL CONSTRAINT DF_email_message_is_active       DEFAULT ((1)),
    is_deleted               bit            NOT NULL CONSTRAINT DF_email_message_is_deleted      DEFAULT ((0)),
    row_version              rowversion     NOT NULL,
    created_at               datetime2(3)   NOT NULL CONSTRAINT DF_email_message_created_at      DEFAULT (sysutcdatetime()),
    updated_at               datetime2(3)   NOT NULL CONSTRAINT DF_email_message_updated_at      DEFAULT (sysutcdatetime()),
    deleted_at               datetime2(3)   NULL,
    created_by               varchar(26)    NOT NULL,
    updated_by               varchar(26)    NOT NULL,
    deleted_by               varchar(26)    NULL,
    CONSTRAINT PK_email_message PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_email_message_tenant_mailbox_graph UNIQUE (tenant_id, mailbox_id, graph_message_id),
    CONSTRAINT UQ_email_message_id_bu                UNIQUE (id, business_unit_id),
    CONSTRAINT FK_email_message_tenant         FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_message_business_unit  FOREIGN KEY (business_unit_id, tenant_id)
                                               REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_message_mailbox        FOREIGN KEY (mailbox_id, business_unit_id)
                                               REFERENCES email.mailbox (id, business_unit_id),
    CONSTRAINT FK_email_message_folder         FOREIGN KEY (folder_id)         REFERENCES email.folder (id),
    CONSTRAINT FK_email_message_from_address   FOREIGN KEY (from_address_id)   REFERENCES email.address (id),
    CONSTRAINT FK_email_message_sender_address FOREIGN KEY (sender_address_id) REFERENCES email.address (id),
    CONSTRAINT FK_email_message_created_by     FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_message_updated_by     FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_message_deleted_by     FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_message_categories_json CHECK ([categories_json] IS NULL OR isjson([categories_json]) = (1)),
    CONSTRAINT CK_email_message_deleted         CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_message_flag_status     CHECK ([flag_status] = 'complete' OR [flag_status] = 'flagged' OR [flag_status] = 'notFlagged' OR [flag_status] IS NULL),
    CONSTRAINT CK_email_message_graph_id_type   CHECK ([graph_id_type] = 'regular' OR [graph_id_type] = 'immutable'),
    CONSTRAINT CK_email_message_importance      CHECK ([importance] = 'high' OR [importance] = 'normal' OR [importance] = 'low' OR [importance] IS NULL),
    CONSTRAINT CK_email_message_inference       CHECK ([inference_classification] = 'other' OR [inference_classification] = 'focused' OR [inference_classification] IS NULL),
    CONSTRAINT CK_email_message_raw_json        CHECK ([raw_json] IS NULL OR isjson([raw_json]) = (1)),
    CONSTRAINT CK_email_message_trans_flag      CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_from_address')
    CREATE INDEX IX_email_message_from_address
        ON email.message (from_address_id) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_sender_address')
    CREATE INDEX IX_email_message_sender_address
        ON email.message (sender_address_id) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_tenant_active_received')
    CREATE INDEX IX_email_message_tenant_active_received
        ON email.message (tenant_id, business_unit_id, received_at DESC) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_tenant_conversation')
    CREATE INDEX IX_email_message_tenant_conversation
        ON email.message (tenant_id, graph_conversation_id) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_tenant_folder_received')
    CREATE INDEX IX_email_message_tenant_folder_received
        ON email.message (tenant_id, folder_id, received_at DESC) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_tenant_internet_message_id')
    CREATE INDEX IX_email_message_tenant_internet_message_id
        ON email.message (tenant_id, internet_message_id) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_message_tenant_mailbox_received')
    CREATE INDEX IX_email_message_tenant_mailbox_received
        ON email.message (tenant_id, mailbox_id, received_at DESC) WHERE is_deleted = 0;
GO

/* =========================================================================
   6. email.recipient  (owned: its message's store)
   ========================================================================= */
IF OBJECT_ID(N'email.recipient', N'U') IS NULL
CREATE TABLE email.recipient (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    message_id       varchar(26)  NOT NULL,
    address_id       varchar(26)  NOT NULL,
    recipient_type   varchar(10)  NOT NULL,
    recipient_order  int          NULL,
    trans_flag       char(1)      NOT NULL CONSTRAINT DF_email_recipient_trans_flag DEFAULT ('A'),
    is_active        bit          NOT NULL CONSTRAINT DF_email_recipient_is_active  DEFAULT ((1)),
    is_deleted       bit          NOT NULL CONSTRAINT DF_email_recipient_is_deleted DEFAULT ((0)),
    row_version      rowversion   NOT NULL,
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_email_recipient_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_email_recipient_updated_at DEFAULT (sysutcdatetime()),
    deleted_at       datetime2(3) NULL,
    created_by       varchar(26)  NOT NULL,
    updated_by       varchar(26)  NOT NULL,
    deleted_by       varchar(26)  NULL,
    CONSTRAINT PK_email_recipient PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_email_recipient_tenant        FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_recipient_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_recipient_message       FOREIGN KEY (message_id, business_unit_id)
                                                REFERENCES email.message (id, business_unit_id),
    CONSTRAINT FK_email_recipient_address       FOREIGN KEY (address_id) REFERENCES email.address (id),
    CONSTRAINT FK_email_recipient_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_recipient_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_recipient_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_recipient_deleted    CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_recipient_trans_flag CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A'),
    CONSTRAINT CK_email_recipient_type       CHECK ([recipient_type] = 'REPLYTO' OR [recipient_type] = 'BCC' OR [recipient_type] = 'CC' OR [recipient_type] = 'TO')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_recipient_tenant_address')
    CREATE INDEX IX_email_recipient_tenant_address
        ON email.recipient (tenant_id, address_id) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_recipient_tenant_message_type')
    CREATE INDEX IX_email_recipient_tenant_message_type
        ON email.recipient (tenant_id, message_id, recipient_type) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_email_recipient_tenant_message_address_type')
    CREATE UNIQUE INDEX UX_email_recipient_tenant_message_address_type
        ON email.recipient (tenant_id, message_id, address_id, recipient_type) WHERE is_deleted = 0;
GO

/* =========================================================================
   7. email.attachment  (owned: its message's store)
   ========================================================================= */
IF OBJECT_ID(N'email.attachment', N'U') IS NULL
CREATE TABLE email.attachment (
    id                  varchar(26)     NOT NULL,
    tenant_id           varchar(26)     NOT NULL,
    business_unit_id    varchar(26)     NOT NULL,
    message_id          varchar(26)     NOT NULL,
    graph_attachment_id nvarchar(500)   NOT NULL,
    attachment_type     varchar(30)     NULL,
    file_name           nvarchar(500)   NULL,
    content_type        nvarchar(255)   NULL,
    file_size_bytes     bigint          NULL,
    is_inline           bit             NOT NULL CONSTRAINT DF_email_attachment_is_inline     DEFAULT ((0)),
    content_id          nvarchar(255)   NULL,
    blob_provider       varchar(50)     NULL     CONSTRAINT DF_email_attachment_blob_provider DEFAULT ('azure_blob'),
    blob_container      nvarchar(255)   NULL,
    blob_path           nvarchar(1000)  NULL,
    blob_etag           nvarchar(255)   NULL,
    blob_content_hash   nvarchar(255)   NULL,
    synced_at           datetime2(3)    NULL,
    downloaded_at       datetime2(3)    NULL,
    trans_flag          char(1)         NOT NULL CONSTRAINT DF_email_attachment_trans_flag    DEFAULT ('A'),
    is_active           bit             NOT NULL CONSTRAINT DF_email_attachment_is_active     DEFAULT ((1)),
    is_deleted          bit             NOT NULL CONSTRAINT DF_email_attachment_is_deleted    DEFAULT ((0)),
    row_version         rowversion      NOT NULL,
    created_at          datetime2(3)    NOT NULL CONSTRAINT DF_email_attachment_created_at    DEFAULT (sysutcdatetime()),
    updated_at          datetime2(3)    NOT NULL CONSTRAINT DF_email_attachment_updated_at    DEFAULT (sysutcdatetime()),
    deleted_at          datetime2(3)    NULL,
    created_by          varchar(26)     NOT NULL,
    updated_by          varchar(26)     NOT NULL,
    deleted_by          varchar(26)     NULL,
    CONSTRAINT PK_email_attachment PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_email_attachment_tenant_message_graph UNIQUE (tenant_id, message_id, graph_attachment_id),
    CONSTRAINT FK_email_attachment_tenant        FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_attachment_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                 REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_attachment_message       FOREIGN KEY (message_id, business_unit_id)
                                                 REFERENCES email.message (id, business_unit_id),
    CONSTRAINT FK_email_attachment_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_attachment_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_attachment_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_attachment_blob_provider CHECK ([blob_provider] = 'gcs' OR [blob_provider] = 's3' OR [blob_provider] = 'azure_blob' OR [blob_provider] IS NULL),
    CONSTRAINT CK_email_attachment_deleted       CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_attachment_trans_flag    CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A'),
    CONSTRAINT CK_email_attachment_type          CHECK ([attachment_type] = 'reference' OR [attachment_type] = 'item' OR [attachment_type] = 'file' OR [attachment_type] IS NULL)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_attachment_tenant_file_name')
    CREATE INDEX IX_email_attachment_tenant_file_name
        ON email.attachment (tenant_id, file_name) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_attachment_tenant_message')
    CREATE INDEX IX_email_attachment_tenant_message
        ON email.attachment (tenant_id, message_id) WHERE is_deleted = 0;
GO

/* =========================================================================
   8. email.sync_state  (owned: its mailbox's store)
   ========================================================================= */
IF OBJECT_ID(N'email.sync_state', N'U') IS NULL
CREATE TABLE email.sync_state (
    id                     varchar(26)   NOT NULL,
    tenant_id              varchar(26)   NOT NULL,
    business_unit_id       varchar(26)   NOT NULL,
    mailbox_id             varchar(26)   NOT NULL,
    folder_id              varchar(26)   NULL,
    provider               varchar(30)   NOT NULL CONSTRAINT DF_email_sync_state_provider    DEFAULT ('microsoft_graph'),
    sync_scope             varchar(30)   NOT NULL CONSTRAINT DF_email_sync_state_scope       DEFAULT ('folder_messages'),
    delta_token            nvarchar(max) NULL,
    last_sync_started_at   datetime2(3)  NULL,
    last_sync_completed_at datetime2(3)  NULL,
    last_success_at        datetime2(3)  NULL,
    last_status            varchar(20)   NULL,
    last_error             nvarchar(max) NULL,
    last_error_at          datetime2(3)  NULL,
    sync_count             int           NOT NULL CONSTRAINT DF_email_sync_state_sync_count  DEFAULT ((0)),
    error_count            int           NOT NULL CONSTRAINT DF_email_sync_state_error_count DEFAULT ((0)),
    trans_flag             char(1)       NOT NULL CONSTRAINT DF_email_sync_state_trans_flag  DEFAULT ('A'),
    is_active              bit           NOT NULL CONSTRAINT DF_email_sync_state_is_active   DEFAULT ((1)),
    is_deleted             bit           NOT NULL CONSTRAINT DF_email_sync_state_is_deleted  DEFAULT ((0)),
    row_version            rowversion    NOT NULL,
    created_at             datetime2(3)  NOT NULL CONSTRAINT DF_email_sync_state_created_at  DEFAULT (sysutcdatetime()),
    updated_at             datetime2(3)  NOT NULL CONSTRAINT DF_email_sync_state_updated_at  DEFAULT (sysutcdatetime()),
    deleted_at             datetime2(3)  NULL,
    created_by             varchar(26)   NOT NULL,
    updated_by             varchar(26)   NOT NULL,
    deleted_by             varchar(26)   NULL,
    CONSTRAINT PK_email_sync_state PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_email_sync_state_tenant        FOREIGN KEY (tenant_id) REFERENCES tenant.tenant (id),
    CONSTRAINT FK_email_sync_state_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                 REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_email_sync_state_mailbox       FOREIGN KEY (mailbox_id, business_unit_id)
                                                 REFERENCES email.mailbox (id, business_unit_id),
    CONSTRAINT FK_email_sync_state_folder        FOREIGN KEY (folder_id) REFERENCES email.folder (id),
    CONSTRAINT FK_email_sync_state_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_sync_state_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_email_sync_state_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_email_sync_state_deleted    CHECK ([is_deleted] = (0) OR [deleted_by] IS NOT NULL AND [deleted_at] IS NOT NULL),
    CONSTRAINT CK_email_sync_state_provider   CHECK ([provider] = 'microsoft_graph'),
    CONSTRAINT CK_email_sync_state_scope      CHECK ([sync_scope] = 'mailbox' OR [sync_scope] = 'attachment_download' OR [sync_scope] = 'folder_messages' OR [sync_scope] = 'folder_list'),
    CONSTRAINT CK_email_sync_state_status     CHECK ([last_status] = 'failed' OR [last_status] = 'success' OR [last_status] = 'running' OR [last_status] = 'pending' OR [last_status] IS NULL),
    CONSTRAINT CK_email_sync_state_trans_flag CHECK ([trans_flag] = 'H' OR [trans_flag] = 'D' OR [trans_flag] = 'A')
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_email_sync_state_tenant_status')
    CREATE INDEX IX_email_sync_state_tenant_status
        ON email.sync_state (tenant_id, last_status, last_sync_started_at) WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_email_sync_state_running_no_folder')
    CREATE UNIQUE INDEX UX_email_sync_state_running_no_folder
        ON email.sync_state (tenant_id, mailbox_id, sync_scope)
        WHERE last_status = 'running' AND folder_id IS NULL AND is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_email_sync_state_running_with_folder')
    CREATE UNIQUE INDEX UX_email_sync_state_running_with_folder
        ON email.sync_state (tenant_id, mailbox_id, folder_id, sync_scope)
        WHERE last_status = 'running' AND folder_id IS NOT NULL AND is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_email_sync_state_tenant_mailbox_folder_scope')
    CREATE UNIQUE INDEX UX_email_sync_state_tenant_mailbox_folder_scope
        ON email.sync_state (tenant_id, mailbox_id, folder_id, sync_scope)
        WHERE folder_id IS NOT NULL AND is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_email_sync_state_tenant_mailbox_scope_no_folder')
    CREATE UNIQUE INDEX UX_email_sync_state_tenant_mailbox_scope_no_folder
        ON email.sync_state (tenant_id, mailbox_id, sync_scope)
        WHERE folder_id IS NULL AND is_deleted = 0;
GO

/* =========================================================================
   9. updated_at triggers (same body as dev2, one per table)
   ========================================================================= */
DECLARE @table sysname, @sql nvarchar(max);
DECLARE trg CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM (VALUES (N'mailbox'), (N'mailbox_credential'), (N'address'), (N'folder'),
                             (N'message'), (N'recipient'), (N'attachment'), (N'sync_state')) AS t (name);
OPEN trg;
FETCH NEXT FROM trg INTO @table;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = REPLACE(N'
CREATE OR ALTER TRIGGER [email].[TR_{t}_updated_at]
ON [email].[{t}]
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [email].[{t}]
    SET    [updated_at] = SYSUTCDATETIME()
    FROM   [email].[{t}] t
    INNER JOIN inserted i ON t.[id] = i.[id];
END;', N'{t}', @table);
    EXEC (@sql);
    FETCH NEXT FROM trg INTO @table;
END;
CLOSE trg;
DEALLOCATE trg;
GO

/* =========================================================================
   10. App login rights
   ========================================================================= */
IF DATABASE_PRINCIPAL_ID(N'deevo_app') IS NULL
    THROW 51210, N'Database user deevo_app does not exist.', 1;

GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::email TO deevo_app;
GO

/* =========================================================================
   11. Copy data from dev2
       #unit: each dev3 tenant's live ROOT and MAIN store, looked up as in dev3_17.
       A tenant without both units is left out, and its rows are counted as skipped.
       #actor: dev2 user id -> the same id in dev3, or the system user when it is missing.
       Parents first; children take their parent's unit from dev3.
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

SELECT s.id AS dev2_id, ISNULL(d.id, '01HYSTEM00000000000000000') AS dev3_id
INTO #actor
FROM deevo_app_dev2.auth.app_user AS s
LEFT JOIN auth.app_user AS d ON d.id = s.id;

/* 11.1 mailbox -> MAIN */
INSERT INTO email.mailbox (
    id, tenant_id, business_unit_id, email_address, display_name, provider, graph_user_id,
    mailbox_type, is_sync_enabled, trans_flag, is_active, is_deleted,
    created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, u.main_id, s.email_address, s.display_name, s.provider, s.graph_user_id,
    s.mailbox_type, s.is_sync_enabled, s.trans_flag, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.mailbox AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.mailbox AS d WHERE d.id = s.id);
PRINT CONCAT('mailbox copied: ', @@ROWCOUNT);

/* 11.2 address -> ROOT */
INSERT INTO email.address (
    id, tenant_id, business_unit_id, email_address, display_name, domain, first_seen_at, last_seen_at,
    trans_flag, is_active, is_deleted, created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, u.root_id, s.email_address, s.display_name, s.domain, s.first_seen_at, s.last_seen_at,
    s.trans_flag, s.is_active, s.is_deleted, s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.address AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.address AS d WHERE d.id = s.id);
PRINT CONCAT('address copied: ', @@ROWCOUNT);

/* 11.3 mailbox children -> their mailbox's unit */
INSERT INTO email.mailbox_credential (
    id, tenant_id, business_unit_id, mailbox_id, provider, azure_tenant_id, auth_mode, credential_ref,
    credential_status, access_token_expires_at, refresh_token_expires_at, last_refreshed_at, consented_at,
    last_error, last_error_at, trans_flag, is_active, is_deleted,
    created_at, updated_at, deleted_at, created_by, updated_by, deleted_by, access_token, refresh_token
)
SELECT
    s.id, s.tenant_id, m.business_unit_id, s.mailbox_id, s.provider, s.azure_tenant_id, s.auth_mode, s.credential_ref,
    s.credential_status, s.access_token_expires_at, s.refresh_token_expires_at, s.last_refreshed_at, s.consented_at,
    s.last_error, s.last_error_at, s.trans_flag, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id, s.access_token, s.refresh_token
FROM deevo_app_dev2.email.mailbox_credential AS s
JOIN email.mailbox AS m ON m.id = s.mailbox_id AND m.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.mailbox_credential AS d WHERE d.id = s.id);
PRINT CONCAT('mailbox_credential copied: ', @@ROWCOUNT);

INSERT INTO email.folder (
    id, tenant_id, business_unit_id, mailbox_id, graph_folder_id, graph_parent_folder_id, parent_folder_id,
    folder_name, child_folder_count, total_item_count, unread_item_count, is_hidden, synced_at, graph_removed_at,
    trans_flag, is_active, is_deleted, created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, m.business_unit_id, s.mailbox_id, s.graph_folder_id, s.graph_parent_folder_id, s.parent_folder_id,
    s.folder_name, s.child_folder_count, s.total_item_count, s.unread_item_count, s.is_hidden, s.synced_at, s.graph_removed_at,
    s.trans_flag, s.is_active, s.is_deleted, s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.folder AS s
JOIN email.mailbox AS m ON m.id = s.mailbox_id AND m.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.folder AS d WHERE d.id = s.id);
PRINT CONCAT('folder copied: ', @@ROWCOUNT);

INSERT INTO email.message (
    id, tenant_id, business_unit_id, mailbox_id, folder_id, graph_message_id, graph_id_type,
    graph_conversation_id, graph_conversation_index, graph_change_key, graph_parent_folder_id,
    from_address_id, sender_address_id, subject, body_preview, body_text, body_html, raw_json,
    internet_message_id, received_at, sent_at, last_modified_at, synced_at, graph_removed_at,
    is_read, is_draft, has_attachments, importance, inference_classification, flag_status,
    categories_json, web_link, trans_flag, is_active, is_deleted,
    created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, m.business_unit_id, s.mailbox_id, s.folder_id, s.graph_message_id, s.graph_id_type,
    s.graph_conversation_id, s.graph_conversation_index, s.graph_change_key, s.graph_parent_folder_id,
    s.from_address_id, s.sender_address_id, s.subject, s.body_preview, s.body_text, s.body_html, s.raw_json,
    s.internet_message_id, s.received_at, s.sent_at, s.last_modified_at, s.synced_at, s.graph_removed_at,
    s.is_read, s.is_draft, s.has_attachments, s.importance, s.inference_classification, s.flag_status,
    s.categories_json, s.web_link, s.trans_flag, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.message AS s
JOIN email.mailbox AS m ON m.id = s.mailbox_id AND m.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.message AS d WHERE d.id = s.id);
PRINT CONCAT('message copied: ', @@ROWCOUNT);

INSERT INTO email.sync_state (
    id, tenant_id, business_unit_id, mailbox_id, folder_id, provider, sync_scope, delta_token,
    last_sync_started_at, last_sync_completed_at, last_success_at, last_status, last_error, last_error_at,
    sync_count, error_count, trans_flag, is_active, is_deleted,
    created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, m.business_unit_id, s.mailbox_id, s.folder_id, s.provider, s.sync_scope, s.delta_token,
    s.last_sync_started_at, s.last_sync_completed_at, s.last_success_at, s.last_status, s.last_error, s.last_error_at,
    s.sync_count, s.error_count, s.trans_flag, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.sync_state AS s
JOIN email.mailbox AS m ON m.id = s.mailbox_id AND m.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.sync_state AS d WHERE d.id = s.id);
PRINT CONCAT('sync_state copied: ', @@ROWCOUNT);

/* 11.4 message children -> their message's unit */
INSERT INTO email.recipient (
    id, tenant_id, business_unit_id, message_id, address_id, recipient_type, recipient_order,
    trans_flag, is_active, is_deleted, created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, m.business_unit_id, s.message_id, s.address_id, s.recipient_type, s.recipient_order,
    s.trans_flag, s.is_active, s.is_deleted, s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.recipient AS s
JOIN email.message AS m ON m.id = s.message_id AND m.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.recipient AS d WHERE d.id = s.id);
PRINT CONCAT('recipient copied: ', @@ROWCOUNT);

INSERT INTO email.attachment (
    id, tenant_id, business_unit_id, message_id, graph_attachment_id, attachment_type, file_name, content_type,
    file_size_bytes, is_inline, content_id, blob_provider, blob_container, blob_path, blob_etag, blob_content_hash,
    synced_at, downloaded_at, trans_flag, is_active, is_deleted,
    created_at, updated_at, deleted_at, created_by, updated_by, deleted_by
)
SELECT
    s.id, s.tenant_id, m.business_unit_id, s.message_id, s.graph_attachment_id, s.attachment_type, s.file_name, s.content_type,
    s.file_size_bytes, s.is_inline, s.content_id, s.blob_provider, s.blob_container, s.blob_path, s.blob_etag, s.blob_content_hash,
    s.synced_at, s.downloaded_at, s.trans_flag, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.deleted_at, cb.dev3_id, ub.dev3_id, db.dev3_id
FROM deevo_app_dev2.email.attachment AS s
JOIN email.message AS m ON m.id = s.message_id AND m.tenant_id = s.tenant_id
JOIN #actor AS cb ON cb.dev2_id = s.created_by
JOIN #actor AS ub ON ub.dev2_id = s.updated_by
LEFT JOIN #actor AS db ON db.dev2_id = s.deleted_by
WHERE NOT EXISTS (SELECT 1 FROM email.attachment AS d WHERE d.id = s.id);
PRINT CONCAT('attachment copied: ', @@ROWCOUNT);

/* =========================================================================
   12. Validation: every dev2 row of a dev3 tenant is here; report skipped rows
   ========================================================================= */
SELECT
    src.table_name,
    src.dev2_rows,
    src.dev2_rows - src.skipped AS expected,
    dst.dev3_rows,
    src.skipped AS skipped_tenant_not_in_dev3
INTO #check
FROM (
              SELECT 'mailbox' AS table_name, COUNT(*) AS dev2_rows, COUNT(*) - COUNT(u.tenant_id) AS skipped FROM deevo_app_dev2.email.mailbox s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'mailbox_credential', COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.mailbox_credential s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'address',            COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.address            s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'folder',             COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.folder             s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'message',            COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.message            s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'recipient',          COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.recipient          s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'attachment',         COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.attachment         s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'sync_state',         COUNT(*), COUNT(*) - COUNT(u.tenant_id) FROM deevo_app_dev2.email.sync_state         s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
) AS src
JOIN (
              SELECT 'mailbox' AS table_name, COUNT(*) AS dev3_rows FROM email.mailbox
    UNION ALL SELECT 'mailbox_credential', COUNT(*) FROM email.mailbox_credential
    UNION ALL SELECT 'address',            COUNT(*) FROM email.address
    UNION ALL SELECT 'folder',             COUNT(*) FROM email.folder
    UNION ALL SELECT 'message',            COUNT(*) FROM email.message
    UNION ALL SELECT 'recipient',          COUNT(*) FROM email.recipient
    UNION ALL SELECT 'attachment',         COUNT(*) FROM email.attachment
    UNION ALL SELECT 'sync_state',         COUNT(*) FROM email.sync_state
) AS dst ON dst.table_name = src.table_name;

SELECT * FROM #check ORDER BY table_name;

IF EXISTS (SELECT 1 FROM #check WHERE dev3_rows <> expected)
    THROW 51211, N'email row counts differ from dev2 (see the table above). Nothing was committed.', 1;

/* Mailboxes per store, for the record */
SELECT t.subdomain, b.code AS business_unit, mb.email_address,
       (SELECT COUNT(*) FROM email.message AS x WHERE x.mailbox_id = mb.id) AS messages
FROM email.mailbox AS mb
JOIN tenant.tenant AS t ON t.id = mb.tenant_id
JOIN tenant.business_unit AS b ON b.id = mb.business_unit_id
ORDER BY t.subdomain, mb.email_address;

COMMIT TRANSACTION;
GO

/*
    Undo (dev3 only; dev2 is untouched):
        DROP TABLE email.attachment, email.recipient, email.sync_state, email.message,
                   email.folder, email.mailbox_credential, email.address, email.mailbox;
        DROP SCHEMA email;
*/
