/*
    dev3_17_crm_schema.sql
    Database: deevo_app_dev3 (reads deevo_app_dev2 on the same server)
    Requires: dev3_10 (ROOT + MAIN units), tenant / auth tables loaded
    Design:   sql/business_unit_database_design.md (§4, §5.1, §8 step 4b)

    Creates the crm schema in dev3 with business units and copies the data from dev2.

    Business unit per table (decided Nov 30, 2026):
      crm.lookup                              shared  -> ROOT (store overrides later)
      crm.account, contact, opportunity,      owned   -> a store; migrated rows -> MAIN
          task, lead
      crm.note                                owned   -> the unit of the record it is on

    Changes against dev2 (crm_table_stru.sql export):
      * business_unit_id NOT NULL after tenant_id, FK (business_unit_id, tenant_id)
        -> tenant.business_unit (id, tenant_id) on every table
      * Same-store FKs: contact / opportunity / task / lead.converted_* point at their
        parent with (parent_id, business_unit_id), so a child can't sit in another store
        or tenant. Lookup references use (lookup_id, tenant_id): same tenant, any unit
      * UQ_lookup_tenant_category_value gains business_unit_id (store override rows)
      * Indexes lead with (tenant_id, business_unit_id, ...)
      * CK_<table>_deleted and FK_<table>_deleted_by (standard soft-delete columns)
      * group_id / description moved next to related columns (were appended by ALTERs)

    Only rows of tenants that exist in dev3 are copied. dev2 also holds CRM rows of
    integration-test tenants created after the dev3 copy; they are skipped and counted.

    Apply as the DDL/owner login. Safe to rerun: tables are created once and rows are
    copied only when missing.
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'crm')
    EXEC (N'CREATE SCHEMA [crm] AUTHORIZATION [dbo]');
GO

/* =========================================================================
   1. crm.lookup  (shared: ROOT)
   ========================================================================= */
IF OBJECT_ID(N'crm.lookup', N'U') IS NULL
CREATE TABLE crm.lookup (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    category         varchar(50)  NOT NULL,
    value            varchar(100) NOT NULL,
    label            varchar(100) NOT NULL,
    description      varchar(255) NULL,
    is_system        bit          NOT NULL CONSTRAINT DF_lookup_is_system     DEFAULT (0),
    is_active        bit          NOT NULL CONSTRAINT DF_lookup_is_active     DEFAULT (1),
    display_order    int          NOT NULL CONSTRAINT DF_lookup_display_order DEFAULT (99),
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_lookup_created_at    DEFAULT (sysutcdatetime()),
    created_by       varchar(26)  NOT NULL,
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_lookup_updated_at    DEFAULT (sysutcdatetime()),
    updated_by       varchar(26)  NOT NULL,
    deleted_at       datetime2(3) NULL,
    deleted_by       varchar(26)  NULL,
    is_deleted       bit          NOT NULL CONSTRAINT DF_lookup_is_deleted    DEFAULT (0),
    row_version      rowversion   NOT NULL,
    CONSTRAINT PK_lookup PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_lookup_id_tenant UNIQUE (id, tenant_id),
    CONSTRAINT FK_lookup_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_lookup_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                       REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_lookup_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_lookup_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_lookup_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_lookup_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UQ_lookup_tenant_bu_category_value')
    CREATE UNIQUE INDEX UQ_lookup_tenant_bu_category_value
        ON crm.lookup (tenant_id, business_unit_id, category, value)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_lookup_tenant_category')
    CREATE INDEX IX_lookup_tenant_category
        ON crm.lookup (tenant_id, business_unit_id, category, display_order)
        INCLUDE (value, label, description, is_system, is_active)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   2. crm.account  (owned: store)
   ========================================================================= */
IF OBJECT_ID(N'crm.account', N'U') IS NULL
CREATE TABLE crm.account (
    id                varchar(26)  NOT NULL,
    tenant_id         varchar(26)  NOT NULL,
    business_unit_id  varchar(26)  NOT NULL,
    parent_account_id varchar(26)  NULL,
    name              varchar(255) NOT NULL,
    type              varchar(30)  NULL,
    group_id          varchar(26)  NULL,
    phone             varchar(30)  NULL,
    email             varchar(255) NULL,
    website           varchar(255) NULL,
    address1          varchar(255) NULL,
    address2          varchar(255) NULL,
    city              varchar(100) NULL,
    state             varchar(100) NULL,
    zip               varchar(20)  NULL,
    country           varchar(100) NULL,
    account_owner_id  varchar(26)  NULL,
    created_at        datetime2(3) NOT NULL CONSTRAINT DF_account_created_at DEFAULT (sysutcdatetime()),
    created_by        varchar(26)  NOT NULL,
    updated_at        datetime2(3) NOT NULL CONSTRAINT DF_account_updated_at DEFAULT (sysutcdatetime()),
    updated_by        varchar(26)  NOT NULL,
    deleted_at        datetime2(3) NULL,
    deleted_by        varchar(26)  NULL,
    is_deleted        bit          NOT NULL CONSTRAINT DF_account_is_deleted DEFAULT (0),
    row_version       rowversion   NOT NULL,
    CONSTRAINT PK_account PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_account_id_bu UNIQUE (id, business_unit_id),
    CONSTRAINT CK_account_type CHECK (type IN ('customer','press','charity','partner','prospect','reseller','other')),
    CONSTRAINT FK_account_tenant_id        FOREIGN KEY (tenant_id)        REFERENCES tenant.tenant (id),
    CONSTRAINT FK_account_business_unit    FOREIGN KEY (business_unit_id, tenant_id)
                                           REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_account_parent_account   FOREIGN KEY (parent_account_id, business_unit_id)
                                           REFERENCES crm.account (id, business_unit_id),
    CONSTRAINT FK_account_group            FOREIGN KEY (group_id, tenant_id) REFERENCES crm.lookup (id, tenant_id),
    CONSTRAINT FK_account_account_owner_id FOREIGN KEY (account_owner_id) REFERENCES auth.tenant_user (id),
    CONSTRAINT FK_account_created_by       FOREIGN KEY (created_by)       REFERENCES auth.app_user (id),
    CONSTRAINT FK_account_updated_by       FOREIGN KEY (updated_by)       REFERENCES auth.app_user (id),
    CONSTRAINT FK_account_deleted_by       FOREIGN KEY (deleted_by)       REFERENCES auth.app_user (id),
    CONSTRAINT CK_account_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_account_tenant_bu')
    CREATE INDEX IX_account_tenant_bu
        ON crm.account (tenant_id, business_unit_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_account_parent')
    CREATE INDEX IX_account_parent
        ON crm.account (parent_account_id)
        WHERE parent_account_id IS NOT NULL AND is_deleted = 0;
GO

/* =========================================================================
   3. crm.contact  (owned: the account's store)
   ========================================================================= */
IF OBJECT_ID(N'crm.contact', N'U') IS NULL
CREATE TABLE crm.contact (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    account_id       varchar(26)  NOT NULL,
    salutation       varchar(10)  NULL,
    first_name       varchar(100) NOT NULL,
    last_name        varchar(100) NOT NULL,
    title            varchar(100) NULL,
    phone            varchar(30)  NULL,
    mobile           varchar(30)  NULL,
    email            varchar(255) NULL,
    address1         varchar(255) NULL,
    address2         varchar(255) NULL,
    city             varchar(100) NULL,
    state            varchar(100) NULL,
    zip              varchar(20)  NULL,
    country          varchar(100) NULL,
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_contact_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)  NOT NULL,
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_contact_updated_at DEFAULT (sysutcdatetime()),
    updated_by       varchar(26)  NOT NULL,
    deleted_at       datetime2(3) NULL,
    deleted_by       varchar(26)  NULL,
    is_deleted       bit          NOT NULL CONSTRAINT DF_contact_is_deleted DEFAULT (0),
    row_version      rowversion   NOT NULL,
    CONSTRAINT PK_contact PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_contact_id_bu UNIQUE (id, business_unit_id),
    CONSTRAINT FK_contact_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_contact_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                        REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_contact_account       FOREIGN KEY (account_id, business_unit_id)
                                        REFERENCES crm.account (id, business_unit_id),
    CONSTRAINT FK_contact_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_contact_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_contact_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_contact_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_contact_tenant_bu')
    CREATE INDEX IX_contact_tenant_bu
        ON crm.contact (tenant_id, business_unit_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_contact_account')
    CREATE INDEX IX_contact_account
        ON crm.contact (account_id)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   4. crm.opportunity  (owned: the account's store)
   ========================================================================= */
IF OBJECT_ID(N'crm.opportunity', N'U') IS NULL
CREATE TABLE crm.opportunity (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    account_id       varchar(26)   NOT NULL,
    name             varchar(255)  NOT NULL,
    group_id         varchar(26)   NULL,
    amount           decimal(18,2) NULL,
    description      varchar(max)  NULL,
    owner_id         varchar(26)   NULL,
    status           varchar(20)   NOT NULL CONSTRAINT DF_opportunity_status     DEFAULT ('none'),
    confidence       tinyint       NULL,
    next_step        varchar(500)  NULL,
    close_date       date          NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_opportunity_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NOT NULL,
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_opportunity_updated_at DEFAULT (sysutcdatetime()),
    updated_by       varchar(26)   NOT NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    is_deleted       bit           NOT NULL CONSTRAINT DF_opportunity_is_deleted DEFAULT (0),
    row_version      rowversion    NOT NULL,
    CONSTRAINT PK_opportunity PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_opportunity_id_bu UNIQUE (id, business_unit_id),
    CONSTRAINT CK_opportunity_confidence CHECK (confidence BETWEEN 0 AND 100),
    CONSTRAINT CK_opportunity_status     CHECK (status IN ('none','qualify','meet','propose','won','lost')),
    CONSTRAINT FK_opportunity_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_opportunity_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                            REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_opportunity_account       FOREIGN KEY (account_id, business_unit_id)
                                            REFERENCES crm.account (id, business_unit_id),
    CONSTRAINT FK_opportunity_group         FOREIGN KEY (group_id, tenant_id) REFERENCES crm.lookup (id, tenant_id),
    CONSTRAINT FK_opportunity_owner_id      FOREIGN KEY (owner_id)   REFERENCES auth.tenant_user (id),
    CONSTRAINT FK_opportunity_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_opportunity_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_opportunity_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_opportunity_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_opportunity_tenant_bu')
    CREATE INDEX IX_opportunity_tenant_bu
        ON crm.opportunity (tenant_id, business_unit_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_opportunity_account')
    CREATE INDEX IX_opportunity_account
        ON crm.opportunity (account_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_opportunity_owner')
    CREATE INDEX IX_opportunity_owner
        ON crm.opportunity (owner_id)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   5. crm.task  (owned: the account's store)
   ========================================================================= */
IF OBJECT_ID(N'crm.task', N'U') IS NULL
CREATE TABLE crm.task (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    account_id       varchar(26)  NOT NULL,
    opportunity_id   varchar(26)  NULL,
    name             varchar(255) NOT NULL,
    owner_id         varchar(26)  NULL,
    due_date         date         NULL,
    status           varchar(20)  NOT NULL CONSTRAINT DF_task_status     DEFAULT ('open'),
    priority         varchar(20)  NOT NULL CONSTRAINT DF_task_priority   DEFAULT ('medium'),
    description      varchar(max) NULL,
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_task_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)  NOT NULL,
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_task_updated_at DEFAULT (sysutcdatetime()),
    updated_by       varchar(26)  NOT NULL,
    deleted_at       datetime2(3) NULL,
    deleted_by       varchar(26)  NULL,
    is_deleted       bit          NOT NULL CONSTRAINT DF_task_is_deleted DEFAULT (0),
    row_version      rowversion   NOT NULL,
    CONSTRAINT PK_task PRIMARY KEY CLUSTERED (id),
    CONSTRAINT CK_task_priority CHECK (priority IN ('low','medium','high')),
    CONSTRAINT CK_task_status   CHECK (status IN ('open','closed','hold')),
    CONSTRAINT FK_task_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_task_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                     REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_task_account       FOREIGN KEY (account_id, business_unit_id)
                                     REFERENCES crm.account (id, business_unit_id),
    CONSTRAINT FK_task_opportunity   FOREIGN KEY (opportunity_id, business_unit_id)
                                     REFERENCES crm.opportunity (id, business_unit_id),
    CONSTRAINT FK_task_owner_id      FOREIGN KEY (owner_id)   REFERENCES auth.tenant_user (id),
    CONSTRAINT FK_task_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_task_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_task_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_task_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_task_tenant_bu')
    CREATE INDEX IX_task_tenant_bu
        ON crm.task (tenant_id, business_unit_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_task_account')
    CREATE INDEX IX_task_account
        ON crm.task (account_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_task_opportunity')
    CREATE INDEX IX_task_opportunity
        ON crm.task (opportunity_id)
        WHERE opportunity_id IS NOT NULL AND is_deleted = 0;
GO

/* =========================================================================
   6. crm.lead  (owned: store; converted records stay in the lead's store)
   ========================================================================= */
IF OBJECT_ID(N'crm.lead', N'U') IS NULL
CREATE TABLE crm.lead (
    id                       varchar(26)   NOT NULL,
    tenant_id                varchar(26)   NOT NULL,
    business_unit_id         varchar(26)   NOT NULL,
    salutation               varchar(10)   NULL,
    first_name               varchar(100)  NOT NULL,
    last_name                varchar(100)  NOT NULL,
    company                  varchar(255)  NULL,
    title                    varchar(100)  NULL,
    email                    varchar(255)  NULL,
    phone                    varchar(30)   NULL,
    mobile                   varchar(30)   NULL,
    website                  varchar(255)  NULL,
    address1                 varchar(255)  NULL,
    address2                 varchar(255)  NULL,
    city                     varchar(100)  NULL,
    state                    varchar(100)  NULL,
    zip                      varchar(20)   NULL,
    country                  varchar(100)  NULL,
    description              varchar(max)  NULL,
    owner_id                 varchar(26)   NULL,
    status                   varchar(20)   NOT NULL CONSTRAINT DF_lead_status        DEFAULT ('new'),
    group_id                 varchar(26)   NULL,
    lead_source_id           varchar(26)   NULL,
    industry_id              varchar(26)   NULL,
    revenue                  decimal(18,2) NULL,
    employees                int           NULL,
    is_hot                   bit           NOT NULL CONSTRAINT DF_lead_is_hot        DEFAULT (0),
    confidence               tinyint       NULL,
    email_opt_out            bit           NOT NULL CONSTRAINT DF_lead_email_opt_out DEFAULT (0),
    is_converted             bit           NOT NULL CONSTRAINT DF_lead_is_converted  DEFAULT (0),
    converted_at             datetime2(3)  NULL,
    converted_by             varchar(26)   NULL,
    converted_account_id     varchar(26)   NULL,
    converted_contact_id     varchar(26)   NULL,
    converted_opportunity_id varchar(26)   NULL,
    created_at               datetime2(3)  NOT NULL CONSTRAINT DF_lead_created_at    DEFAULT (sysutcdatetime()),
    created_by               varchar(26)   NOT NULL,
    updated_at               datetime2(3)  NOT NULL CONSTRAINT DF_lead_updated_at    DEFAULT (sysutcdatetime()),
    updated_by               varchar(26)   NOT NULL,
    deleted_at               datetime2(3)  NULL,
    deleted_by               varchar(26)   NULL,
    is_deleted               bit           NOT NULL CONSTRAINT DF_lead_is_deleted    DEFAULT (0),
    row_version              rowversion    NOT NULL,
    CONSTRAINT PK_lead PRIMARY KEY CLUSTERED (id),
    CONSTRAINT CK_lead_confidence CHECK (confidence BETWEEN 0 AND 100),
    CONSTRAINT CK_lead_status     CHECK (status IN ('new','contacted','in_progress','qualified','unqualified','lost')),
    CONSTRAINT FK_lead_tenant_id             FOREIGN KEY (tenant_id)    REFERENCES tenant.tenant (id),
    CONSTRAINT FK_lead_business_unit         FOREIGN KEY (business_unit_id, tenant_id)
                                             REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_lead_owner_id              FOREIGN KEY (owner_id)     REFERENCES auth.tenant_user (id),
    CONSTRAINT FK_lead_group                 FOREIGN KEY (group_id, tenant_id)       REFERENCES crm.lookup (id, tenant_id),
    CONSTRAINT FK_lead_lead_source           FOREIGN KEY (lead_source_id, tenant_id) REFERENCES crm.lookup (id, tenant_id),
    CONSTRAINT FK_lead_industry              FOREIGN KEY (industry_id, tenant_id)    REFERENCES crm.lookup (id, tenant_id),
    CONSTRAINT FK_lead_converted_by          FOREIGN KEY (converted_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_lead_converted_account     FOREIGN KEY (converted_account_id, business_unit_id)
                                             REFERENCES crm.account (id, business_unit_id),
    CONSTRAINT FK_lead_converted_contact     FOREIGN KEY (converted_contact_id, business_unit_id)
                                             REFERENCES crm.contact (id, business_unit_id),
    CONSTRAINT FK_lead_converted_opportunity FOREIGN KEY (converted_opportunity_id, business_unit_id)
                                             REFERENCES crm.opportunity (id, business_unit_id),
    CONSTRAINT FK_lead_created_by            FOREIGN KEY (created_by)   REFERENCES auth.app_user (id),
    CONSTRAINT FK_lead_updated_by            FOREIGN KEY (updated_by)   REFERENCES auth.app_user (id),
    CONSTRAINT FK_lead_deleted_by            FOREIGN KEY (deleted_by)   REFERENCES auth.app_user (id),
    CONSTRAINT CK_lead_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_lead_tenant_bu')
    CREATE INDEX IX_lead_tenant_bu
        ON crm.lead (tenant_id, business_unit_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_lead_status')
    CREATE INDEX IX_lead_status
        ON crm.lead (tenant_id, business_unit_id, status)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_lead_owner')
    CREATE INDEX IX_lead_owner
        ON crm.lead (owner_id)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   7. crm.note  (owned: the unit of the record it is attached to)
      entity_id is polymorphic, so the unit can't be FK-checked; the service
      copies it from the parent and the validation below checks the migration.
   ========================================================================= */
IF OBJECT_ID(N'crm.note', N'U') IS NULL
CREATE TABLE crm.note (
    id               varchar(26)  NOT NULL,
    tenant_id        varchar(26)  NOT NULL,
    business_unit_id varchar(26)  NOT NULL,
    entity_type      varchar(30)  NOT NULL,
    entity_id        varchar(26)  NOT NULL,
    body             varchar(max) NOT NULL,
    created_at       datetime2(3) NOT NULL CONSTRAINT DF_note_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)  NOT NULL,
    updated_at       datetime2(3) NOT NULL CONSTRAINT DF_note_updated_at DEFAULT (sysutcdatetime()),
    updated_by       varchar(26)  NOT NULL,
    deleted_at       datetime2(3) NULL,
    deleted_by       varchar(26)  NULL,
    is_deleted       bit          NOT NULL CONSTRAINT DF_note_is_deleted DEFAULT (0),
    row_version      rowversion   NOT NULL,
    CONSTRAINT PK_note PRIMARY KEY CLUSTERED (id),
    CONSTRAINT CK_note_entity_type CHECK (entity_type IN ('account','contact','opportunity','task','lead')),
    CONSTRAINT FK_note_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_note_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                     REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_note_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_note_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_note_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_note_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_note_entity')
    CREATE INDEX IX_note_entity
        ON crm.note (tenant_id, business_unit_id, entity_type, entity_id)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   8. App login rights (same as the other framework schemas in dev3)
   ========================================================================= */
IF DATABASE_PRINCIPAL_ID(N'deevo_app') IS NULL
    THROW 51170, N'Database user deevo_app does not exist.', 1;

GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::crm TO deevo_app;
GO

/* =========================================================================
   9. Copy data from dev2
      #unit: each dev3 tenant's live ROOT and MAIN store. Looked up, not computed:
      the ids in dev3 do not follow the hash formula in dev3_10's header.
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

/* 9.1 lookup -> ROOT */
INSERT INTO crm.lookup (
    id, tenant_id, business_unit_id, category, value, label, description,
    is_system, is_active, display_order,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, u.root_id, s.category, s.value, s.label, s.description,
    s.is_system, s.is_active, s.display_order,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.lookup AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM crm.lookup AS d WHERE d.id = s.id);
PRINT CONCAT('lookup copied: ', @@ROWCOUNT);

/* 9.2 account -> MAIN (one statement, so parent accounts resolve within it) */
INSERT INTO crm.account (
    id, tenant_id, business_unit_id, parent_account_id, name, type, group_id,
    phone, email, website, address1, address2, city, state, zip, country, account_owner_id,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, u.main_id, s.parent_account_id, s.name, s.type, s.group_id,
    s.phone, s.email, s.website, s.address1, s.address2, s.city, s.state, s.zip, s.country, s.account_owner_id,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.account AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM crm.account AS d WHERE d.id = s.id);
PRINT CONCAT('account copied: ', @@ROWCOUNT);

/* 9.3 contact -> MAIN */
INSERT INTO crm.contact (
    id, tenant_id, business_unit_id, account_id, salutation, first_name, last_name, title,
    phone, mobile, email, address1, address2, city, state, zip, country,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, u.main_id, s.account_id, s.salutation, s.first_name, s.last_name, s.title,
    s.phone, s.mobile, s.email, s.address1, s.address2, s.city, s.state, s.zip, s.country,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.contact AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM crm.contact AS d WHERE d.id = s.id);
PRINT CONCAT('contact copied: ', @@ROWCOUNT);

/* 9.4 opportunity -> MAIN */
INSERT INTO crm.opportunity (
    id, tenant_id, business_unit_id, account_id, name, group_id, amount, description,
    owner_id, status, confidence, next_step, close_date,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, u.main_id, s.account_id, s.name, s.group_id, s.amount, s.description,
    s.owner_id, s.status, s.confidence, s.next_step, s.close_date,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.opportunity AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM crm.opportunity AS d WHERE d.id = s.id);
PRINT CONCAT('opportunity copied: ', @@ROWCOUNT);

/* 9.5 task -> MAIN */
INSERT INTO crm.task (
    id, tenant_id, business_unit_id, account_id, opportunity_id, name, owner_id,
    due_date, status, priority, description,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, u.main_id, s.account_id, s.opportunity_id, s.name, s.owner_id,
    s.due_date, s.status, s.priority, s.description,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.task AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM crm.task AS d WHERE d.id = s.id);
PRINT CONCAT('task copied: ', @@ROWCOUNT);

/* 9.6 lead -> MAIN */
INSERT INTO crm.lead (
    id, tenant_id, business_unit_id, salutation, first_name, last_name, company, title,
    email, phone, mobile, website, address1, address2, city, state, zip, country,
    description, owner_id, status, group_id, lead_source_id, industry_id,
    revenue, employees, is_hot, confidence, email_opt_out,
    is_converted, converted_at, converted_by,
    converted_account_id, converted_contact_id, converted_opportunity_id,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, u.main_id, s.salutation, s.first_name, s.last_name, s.company, s.title,
    s.email, s.phone, s.mobile, s.website, s.address1, s.address2, s.city, s.state, s.zip, s.country,
    s.description, s.owner_id, s.status, s.group_id, s.lead_source_id, s.industry_id,
    s.revenue, s.employees, s.is_hot, s.confidence, s.email_opt_out,
    s.is_converted, s.converted_at, s.converted_by,
    s.converted_account_id, s.converted_contact_id, s.converted_opportunity_id,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.lead AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM crm.lead AS d WHERE d.id = s.id);
PRINT CONCAT('lead copied: ', @@ROWCOUNT);

/* 9.7 note -> the unit of its record (already copied above) */
INSERT INTO crm.note (
    id, tenant_id, business_unit_id, entity_type, entity_id, body,
    created_at, created_by, updated_at, updated_by, deleted_at, deleted_by, is_deleted
)
SELECT
    s.id, s.tenant_id, parent.business_unit_id, s.entity_type, s.entity_id, s.body,
    s.created_at, s.created_by, s.updated_at, s.updated_by, s.deleted_at, s.deleted_by, s.is_deleted
FROM deevo_app_dev2.crm.note AS s
CROSS APPLY (
              SELECT business_unit_id FROM crm.account     WHERE s.entity_type = 'account'     AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.contact     WHERE s.entity_type = 'contact'     AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.opportunity WHERE s.entity_type = 'opportunity' AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.task        WHERE s.entity_type = 'task'        AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.lead        WHERE s.entity_type = 'lead'        AND id = s.entity_id AND tenant_id = s.tenant_id
) AS parent
WHERE NOT EXISTS (SELECT 1 FROM crm.note AS d WHERE d.id = s.id);
PRINT CONCAT('note copied: ', @@ROWCOUNT);

/* =========================================================================
   10. Validation: every dev2 row of a dev3 tenant is here; report skipped rows
   ========================================================================= */
SELECT
    src.table_name,
    src.dev2_rows,
    src.dev2_rows - src.skipped AS expected,
    dst.dev3_rows,
    src.skipped AS skipped_tenant_not_in_dev3
INTO #check
FROM (
              SELECT 'lookup' AS table_name,      COUNT(*) AS dev2_rows, SUM(IIF(u.tenant_id IS NULL, 1, 0)) AS skipped FROM deevo_app_dev2.crm.lookup      s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'account',     COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.crm.account     s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'contact',     COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.crm.contact     s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'opportunity', COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.crm.opportunity s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'task',        COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.crm.task        s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'lead',        COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.crm.lead        s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'note',        COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.crm.note        s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
) AS src
JOIN (
              SELECT 'lookup' AS table_name, COUNT(*) AS dev3_rows FROM crm.lookup
    UNION ALL SELECT 'account',     COUNT(*) FROM crm.account
    UNION ALL SELECT 'contact',     COUNT(*) FROM crm.contact
    UNION ALL SELECT 'opportunity', COUNT(*) FROM crm.opportunity
    UNION ALL SELECT 'task',        COUNT(*) FROM crm.task
    UNION ALL SELECT 'lead',        COUNT(*) FROM crm.lead
    UNION ALL SELECT 'note',        COUNT(*) FROM crm.note
) AS dst ON dst.table_name = src.table_name;

SELECT * FROM #check ORDER BY table_name;

IF EXISTS (SELECT 1 FROM #check WHERE dev3_rows <> expected)
    THROW 51171, N'CRM row counts differ from dev2 (see the table above). Nothing was committed.', 1;

COMMIT TRANSACTION;
GO

/*
    Undo (dev3 only; dev2 is untouched):
        DROP TABLE crm.note, crm.lead, crm.task, crm.opportunity, crm.contact, crm.account, crm.lookup;
        DROP SCHEMA crm;
*/
