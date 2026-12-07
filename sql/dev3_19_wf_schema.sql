/*
    SUPERSEDED by dev3_23_wf_schema_v2.sql (Dec 6, 2026). dev3_23 drops and recreates the wf
    tables for the v2 engine. Do not run this script again.
*/
/*
    dev3_19_wf_schema.sql
    Database: deevo_app_dev3 (reads deevo_app_dev2 on the same server)
    Requires: dev3_10 (ROOT + MAIN units), dev3_17 (crm, for instances linked to CRM records)
    Design:   sql/business_unit_database_design.md (§4, §5.1, §8 step 4b)

    Creates the wf (workflow) schema in dev3 with business units and copies the data from dev2.

    Business unit per table (decided Dec 1, 2026):
      wf.wf_template, wf_step_def        shared  -> ROOT (company-wide templates)
      wf.wf_instance                     owned   -> a store; migrated rows -> the store of the
                                                    CRM record in entity_type / entity_id, else MAIN
      wf.wf_step_instance,               owned   -> their instance's store
          wf_instance_comment, wf_instance_file

    Changes against dev2 (read from deevo_app_dev2 sys.* on Dec 1, 2026):
      * business_unit_id NOT NULL after tenant_id, FK (business_unit_id, tenant_id)
        -> tenant.business_unit (id, tenant_id) on every table
      * Same-unit FKs: step defs point at their template, and step instances, comments and
        files at their instance, with (parent_id, business_unit_id), so a child can't sit in
        another store or tenant. Comments and files point at their step with
        (step_instance_id, instance_id, business_unit_id): the step belongs to the same run
      * New same-tenant FKs (dev2 had none): wf_instance.template_id and
        wf_step_instance.template_id -> wf_template, wf_step_instance.step_def_id ->
        wf_step_def. A run (store) uses a template (root): same tenant, any unit
      * The (tenant_id, id) unique keys that only served as FK targets are replaced by
        (id, business_unit_id) / (id, tenant_id)
      * Indexes on wf_instance and the assignee index lead with (tenant_id, business_unit_id, ...)
      * deevo_app gets schema-level rights on wf (dev2 granted each table)

    Unchanged on purpose: column types and order, checks, defaults, UQ_wf_template_tenant_name
    (template names stay unique per tenant), nullable created_by / updated_by on
    wf_template and wf_step_def (the deevo_wf models declare them nullable).

    Only rows of tenants that exist in dev3 are copied. dev2 also holds wf rows of
    integration-test tenants (subdomain wf-*) created after the dev3 copy; they are skipped
    and counted.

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

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'wf')
    EXEC (N'CREATE SCHEMA [wf] AUTHORIZATION [dbo]');
GO

/* =========================================================================
   1. wf.wf_template  (shared: ROOT)
   ========================================================================= */
IF OBJECT_ID(N'wf.wf_template', N'U') IS NULL
CREATE TABLE wf.wf_template (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    name             nvarchar(255) NOT NULL,
    description      nvarchar(500) NULL,
    category         varchar(26)   NULL,
    tags             nvarchar(500) NULL,
    trigger_type     varchar(30)   NOT NULL CONSTRAINT DF_wf_template_trigger_type DEFAULT ('manual'),
    trigger_config   nvarchar(max) NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_wf_template_is_active    DEFAULT (1),
    is_deleted       bit           NOT NULL CONSTRAINT DF_wf_template_is_deleted   DEFAULT (0),
    row_version      rowversion    NOT NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_template_created_at   DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_template_updated_at   DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NULL,
    updated_by       varchar(26)   NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    CONSTRAINT PK_wf_template PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_wf_template_id_tenant UNIQUE (id, tenant_id),
    CONSTRAINT UQ_wf_template_id_bu     UNIQUE (id, business_unit_id),
    CONSTRAINT CK_wf_template_trigger_type        CHECK (trigger_type IN ('manual','schedule','api')),
    CONSTRAINT CK_wf_template_trigger_config_json CHECK (trigger_config IS NULL OR ISJSON(trigger_config, OBJECT) = 1),
    CONSTRAINT FK_wf_template_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_wf_template_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                            REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_wf_template_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_template_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_template_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_wf_template_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UQ_wf_template_tenant_name')
    CREATE UNIQUE INDEX UQ_wf_template_tenant_name
        ON wf.wf_template (tenant_id, name)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_template_tenant_bu')
    CREATE INDEX IX_wf_template_tenant_bu
        ON wf.wf_template (tenant_id, business_unit_id)
        INCLUDE (name, category, trigger_type, is_active)
        WHERE is_deleted = 0;
GO

/* =========================================================================
   2. wf.wf_step_def  (shared: its template's unit)
   ========================================================================= */
IF OBJECT_ID(N'wf.wf_step_def', N'U') IS NULL
CREATE TABLE wf.wf_step_def (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    template_id      varchar(26)   NOT NULL,
    name             nvarchar(255) NOT NULL,
    description      nvarchar(500) NULL,
    step_type        varchar(30)   NOT NULL,
    step_order       int           NOT NULL CONSTRAINT DF_wf_step_def_step_order DEFAULT (1),
    performer_role   varchar(20)   NULL,
    days_to_complete int           NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_wf_step_def_is_active  DEFAULT (1),
    is_deleted       bit           NOT NULL CONSTRAINT DF_wf_step_def_is_deleted DEFAULT (0),
    row_version      rowversion    NOT NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_step_def_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_step_def_updated_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NULL,
    updated_by       varchar(26)   NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    CONSTRAINT PK_wf_step_def PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_wf_step_def_id_tenant UNIQUE (id, tenant_id),
    CONSTRAINT CK_wf_step_def_step_type        CHECK (step_type IN ('approval','task','notification','automated')),
    CONSTRAINT CK_wf_step_def_step_order       CHECK (step_order >= 1),
    CONSTRAINT CK_wf_step_def_performer_role   CHECK (performer_role IS NULL OR performer_role IN ('employee','customer','vendor')),
    CONSTRAINT CK_wf_step_def_performer_role_by_type CHECK (
           (step_type IN ('approval','task') AND performer_role IS NOT NULL)
        OR (step_type IN ('notification','automated') AND performer_role IS NULL)),
    CONSTRAINT CK_wf_step_def_days_to_complete CHECK (days_to_complete IS NULL OR days_to_complete > 0),
    CONSTRAINT CK_wf_step_def_days_to_complete_type CHECK (
        step_type NOT IN ('notification','automated') OR days_to_complete IS NULL),
    CONSTRAINT FK_wf_step_def_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_wf_step_def_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                            REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_wf_step_def_template      FOREIGN KEY (template_id, business_unit_id)
                                            REFERENCES wf.wf_template (id, business_unit_id),
    CONSTRAINT FK_wf_step_def_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_step_def_updated_by    FOREIGN KEY (updated_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_step_def_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_wf_step_def_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UQ_wf_step_def_template_order')
    CREATE UNIQUE INDEX UQ_wf_step_def_template_order
        ON wf.wf_step_def (tenant_id, template_id, step_order)
        INCLUDE (name, step_type, performer_role, days_to_complete, is_active)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_step_def_template_id')
    CREATE INDEX IX_wf_step_def_template_id
        ON wf.wf_step_def (template_id);
GO

/* =========================================================================
   3. wf.wf_instance  (owned: store)
      entity_type / entity_id is polymorphic (a CRM record), so its unit can't be
      FK-checked; the service must start a run in the record's store.
   ========================================================================= */
IF OBJECT_ID(N'wf.wf_instance', N'U') IS NULL
CREATE TABLE wf.wf_instance (
    id                 varchar(26)   NOT NULL,
    tenant_id          varchar(26)   NOT NULL,
    business_unit_id   varchar(26)   NOT NULL,
    template_id        varchar(26)   NOT NULL,
    template_name      nvarchar(255) NOT NULL,
    description        nvarchar(500) NULL,
    category           varchar(26)   NULL,
    entity_type        varchar(30)   NULL,
    entity_id          varchar(26)   NULL,
    user_id            varchar(26)   NULL,
    priority           varchar(20)   NOT NULL CONSTRAINT DF_wf_instance_priority   DEFAULT ('normal'),
    triggered_by       varchar(26)   NOT NULL,
    status             varchar(20)   NOT NULL CONSTRAINT DF_wf_instance_status     DEFAULT ('active'),
    current_step_order int           NULL,
    days_to_complete   int           NULL,
    started_at         datetime2(3)  NOT NULL CONSTRAINT DF_wf_instance_started_at DEFAULT (sysutcdatetime()),
    due_dt             datetime2(3)  NULL,
    completed_at       datetime2(3)  NULL,
    is_active          bit           NOT NULL CONSTRAINT DF_wf_instance_is_active  DEFAULT (1),
    is_deleted         bit           NOT NULL CONSTRAINT DF_wf_instance_is_deleted DEFAULT (0),
    row_version        rowversion    NOT NULL,
    created_at         datetime2(3)  NOT NULL CONSTRAINT DF_wf_instance_created_at DEFAULT (sysutcdatetime()),
    updated_at         datetime2(3)  NOT NULL CONSTRAINT DF_wf_instance_updated_at DEFAULT (sysutcdatetime()),
    created_by         varchar(26)   NOT NULL,
    updated_by         varchar(26)   NOT NULL,
    deleted_at         datetime2(3)  NULL,
    deleted_by         varchar(26)   NULL,
    CONSTRAINT PK_wf_instance PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_wf_instance_id_bu UNIQUE (id, business_unit_id),
    CONSTRAINT CK_wf_instance_status   CHECK (status IN ('active','completed','rejected','cancelled','on_hold')),
    CONSTRAINT CK_wf_instance_priority CHECK (priority IN ('low','normal','high','urgent')),
    CONSTRAINT CK_wf_instance_completed_at CHECK (completed_at IS NULL OR status IN ('completed','rejected','cancelled')),
    CONSTRAINT CK_wf_instance_days_to_complete CHECK (days_to_complete IS NULL OR days_to_complete > 0),
    CONSTRAINT CK_wf_instance_entity_pair CHECK (
           (entity_type IS NULL AND entity_id IS NULL)
        OR (entity_type IS NOT NULL AND entity_id IS NOT NULL)),
    CONSTRAINT FK_wf_instance_tenant_id     FOREIGN KEY (tenant_id)    REFERENCES tenant.tenant (id),
    CONSTRAINT FK_wf_instance_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                            REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_wf_instance_template      FOREIGN KEY (template_id, tenant_id)
                                            REFERENCES wf.wf_template (id, tenant_id),
    CONSTRAINT FK_wf_instance_user_id       FOREIGN KEY (user_id)      REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_instance_triggered_by  FOREIGN KEY (triggered_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_instance_created_by    FOREIGN KEY (created_by)   REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_instance_updated_by    FOREIGN KEY (updated_by)   REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_instance_deleted_by    FOREIGN KEY (deleted_by)   REFERENCES auth.app_user (id),
    CONSTRAINT CK_wf_instance_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_tenant_status')
    CREATE INDEX IX_wf_instance_tenant_status
        ON wf.wf_instance (tenant_id, business_unit_id, status)
        INCLUDE (template_name, priority, user_id, current_step_order, due_dt, is_active)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_tenant_template')
    CREATE INDEX IX_wf_instance_tenant_template
        ON wf.wf_instance (tenant_id, business_unit_id, template_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_tenant_user')
    CREATE INDEX IX_wf_instance_tenant_user
        ON wf.wf_instance (tenant_id, business_unit_id, user_id, status)
        WHERE is_deleted = 0 AND user_id IS NOT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_tenant_due_dt')
    CREATE INDEX IX_wf_instance_tenant_due_dt
        ON wf.wf_instance (tenant_id, business_unit_id, due_dt)
        WHERE is_deleted = 0 AND due_dt IS NOT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_tenant_entity')
    CREATE INDEX IX_wf_instance_tenant_entity
        ON wf.wf_instance (tenant_id, business_unit_id, entity_type, entity_id)
        WHERE is_deleted = 0 AND entity_id IS NOT NULL;
GO

/* =========================================================================
   4. wf.wf_step_instance  (owned: its instance's store)
      assignee_id is polymorphic (performer_role employee -> auth.app_user,
      customer / vendor -> crm.account), so it has no FK, as in dev2.
   ========================================================================= */
IF OBJECT_ID(N'wf.wf_step_instance', N'U') IS NULL
CREATE TABLE wf.wf_step_instance (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    instance_id      varchar(26)   NOT NULL,
    template_id      varchar(26)   NULL,
    step_def_id      varchar(26)   NULL,
    is_adhoc         bit           NOT NULL CONSTRAINT DF_wf_step_instance_is_adhoc DEFAULT (0),
    step_order       int           NOT NULL,
    step_name        nvarchar(255) NOT NULL,
    step_type        varchar(30)   NOT NULL,
    performer_role   varchar(20)   NULL,
    days_to_complete int           NULL,
    assignee_id      varchar(26)   NULL,
    status           varchar(20)   NOT NULL CONSTRAINT DF_wf_step_instance_status   DEFAULT ('pending'),
    description      nvarchar(500) NULL,
    activated_at     datetime2(3)  NULL,
    due_dt           datetime2(3)  NULL,
    completed_at     datetime2(3)  NULL,
    actioned_by      varchar(26)   NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_wf_step_instance_is_active  DEFAULT (1),
    is_deleted       bit           NOT NULL CONSTRAINT DF_wf_step_instance_is_deleted DEFAULT (0),
    row_version      rowversion    NOT NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_step_instance_created_at DEFAULT (sysutcdatetime()),
    updated_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_step_instance_updated_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NOT NULL,
    updated_by       varchar(26)   NOT NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    CONSTRAINT PK_wf_step_instance PRIMARY KEY CLUSTERED (id),
    CONSTRAINT UQ_wf_step_instance_id_instance_bu UNIQUE (id, instance_id, business_unit_id),
    CONSTRAINT CK_wf_step_instance_status      CHECK (status IN ('pending','active','completed','rejected','skipped')),
    CONSTRAINT CK_wf_step_instance_step_type   CHECK (step_type IN ('approval','task','notification','automated')),
    CONSTRAINT CK_wf_step_instance_step_order  CHECK (step_order >= 1),
    CONSTRAINT CK_wf_step_instance_adhoc CHECK (
           (is_adhoc = 0 AND step_def_id IS NOT NULL)
        OR (is_adhoc = 1 AND step_def_id IS NULL)),
    CONSTRAINT CK_wf_step_instance_performer_role CHECK (performer_role IS NULL OR performer_role IN ('employee','customer','vendor')),
    CONSTRAINT CK_wf_step_instance_performer_role_by_type CHECK (
           (step_type IN ('approval','task') AND performer_role IS NOT NULL)
        OR (step_type IN ('notification','automated') AND performer_role IS NULL)),
    CONSTRAINT CK_wf_step_instance_assignee_type CHECK (
        step_type NOT IN ('notification','automated') OR assignee_id IS NULL),
    CONSTRAINT CK_wf_step_instance_days_to_complete CHECK (days_to_complete IS NULL OR days_to_complete > 0),
    CONSTRAINT CK_wf_step_instance_days_type CHECK (
        step_type NOT IN ('notification','automated') OR days_to_complete IS NULL),
    CONSTRAINT FK_wf_step_instance_tenant_id     FOREIGN KEY (tenant_id)   REFERENCES tenant.tenant (id),
    CONSTRAINT FK_wf_step_instance_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                 REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_wf_step_instance_instance      FOREIGN KEY (instance_id, business_unit_id)
                                                 REFERENCES wf.wf_instance (id, business_unit_id),
    CONSTRAINT FK_wf_step_instance_template      FOREIGN KEY (template_id, tenant_id)
                                                 REFERENCES wf.wf_template (id, tenant_id),
    CONSTRAINT FK_wf_step_instance_step_def      FOREIGN KEY (step_def_id, tenant_id)
                                                 REFERENCES wf.wf_step_def (id, tenant_id),
    CONSTRAINT FK_wf_step_instance_actioned_by   FOREIGN KEY (actioned_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_step_instance_created_by    FOREIGN KEY (created_by)  REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_step_instance_updated_by    FOREIGN KEY (updated_by)  REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_step_instance_deleted_by    FOREIGN KEY (deleted_by)  REFERENCES auth.app_user (id),
    CONSTRAINT CK_wf_step_instance_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UQ_wf_step_instance_order')
    CREATE UNIQUE INDEX UQ_wf_step_instance_order
        ON wf.wf_step_instance (tenant_id, instance_id, step_order)
        INCLUDE (step_name, step_type, performer_role, assignee_id, status, due_dt, is_active)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_step_instance_instance_id')
    CREATE INDEX IX_wf_step_instance_instance_id
        ON wf.wf_step_instance (instance_id);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_step_instance_assignee')
    CREATE INDEX IX_wf_step_instance_assignee
        ON wf.wf_step_instance (tenant_id, business_unit_id, performer_role, assignee_id, status)
        INCLUDE (instance_id, step_name, step_type, due_dt)
        WHERE is_deleted = 0 AND assignee_id IS NOT NULL;
GO

/* =========================================================================
   5. wf.wf_instance_comment  (owned: its instance's store; append-only)
   ========================================================================= */
IF OBJECT_ID(N'wf.wf_instance_comment', N'U') IS NULL
CREATE TABLE wf.wf_instance_comment (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    instance_id      varchar(26)   NOT NULL,
    step_instance_id varchar(26)   NULL,
    comment          nvarchar(500) NOT NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_wf_instance_comment_is_active  DEFAULT (1),
    is_deleted       bit           NOT NULL CONSTRAINT DF_wf_instance_comment_is_deleted DEFAULT (0),
    row_version      rowversion    NOT NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_instance_comment_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NOT NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    CONSTRAINT PK_wf_instance_comment PRIMARY KEY CLUSTERED (id),
    CONSTRAINT FK_wf_instance_comment_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_wf_instance_comment_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                    REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_wf_instance_comment_instance      FOREIGN KEY (instance_id, business_unit_id)
                                                    REFERENCES wf.wf_instance (id, business_unit_id),
    CONSTRAINT FK_wf_instance_comment_step_instance FOREIGN KEY (step_instance_id, instance_id, business_unit_id)
                                                    REFERENCES wf.wf_step_instance (id, instance_id, business_unit_id),
    CONSTRAINT FK_wf_instance_comment_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_instance_comment_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_wf_instance_comment_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_comment_instance')
    CREATE INDEX IX_wf_instance_comment_instance
        ON wf.wf_instance_comment (tenant_id, instance_id, created_at)
        INCLUDE (step_instance_id, comment, created_by, is_active)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_comment_step')
    CREATE INDEX IX_wf_instance_comment_step
        ON wf.wf_instance_comment (step_instance_id, created_at)
        WHERE is_deleted = 0 AND step_instance_id IS NOT NULL;
GO

/* =========================================================================
   6. wf.wf_instance_file  (owned: its instance's store; append-only)
   ========================================================================= */
IF OBJECT_ID(N'wf.wf_instance_file', N'U') IS NULL
CREATE TABLE wf.wf_instance_file (
    id               varchar(26)   NOT NULL,
    tenant_id        varchar(26)   NOT NULL,
    business_unit_id varchar(26)   NOT NULL,
    instance_id      varchar(26)   NOT NULL,
    step_instance_id varchar(26)   NULL,
    file_name        nvarchar(255) NOT NULL,
    file_size        bigint        NOT NULL,
    file_type        varchar(100)  NOT NULL,
    storage_path     varchar(500)  NOT NULL,
    is_active        bit           NOT NULL CONSTRAINT DF_wf_instance_file_is_active  DEFAULT (1),
    is_deleted       bit           NOT NULL CONSTRAINT DF_wf_instance_file_is_deleted DEFAULT (0),
    row_version      rowversion    NOT NULL,
    created_at       datetime2(3)  NOT NULL CONSTRAINT DF_wf_instance_file_created_at DEFAULT (sysutcdatetime()),
    created_by       varchar(26)   NOT NULL,
    deleted_at       datetime2(3)  NULL,
    deleted_by       varchar(26)   NULL,
    CONSTRAINT PK_wf_instance_file PRIMARY KEY CLUSTERED (id),
    CONSTRAINT CK_wf_instance_file_size CHECK (file_size > 0),
    CONSTRAINT FK_wf_instance_file_tenant_id     FOREIGN KEY (tenant_id)  REFERENCES tenant.tenant (id),
    CONSTRAINT FK_wf_instance_file_business_unit FOREIGN KEY (business_unit_id, tenant_id)
                                                 REFERENCES tenant.business_unit (id, tenant_id),
    CONSTRAINT FK_wf_instance_file_instance      FOREIGN KEY (instance_id, business_unit_id)
                                                 REFERENCES wf.wf_instance (id, business_unit_id),
    CONSTRAINT FK_wf_instance_file_step_instance FOREIGN KEY (step_instance_id, instance_id, business_unit_id)
                                                 REFERENCES wf.wf_step_instance (id, instance_id, business_unit_id),
    CONSTRAINT FK_wf_instance_file_created_by    FOREIGN KEY (created_by) REFERENCES auth.app_user (id),
    CONSTRAINT FK_wf_instance_file_deleted_by    FOREIGN KEY (deleted_by) REFERENCES auth.app_user (id),
    CONSTRAINT CK_wf_instance_file_deleted CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_file_instance')
    CREATE INDEX IX_wf_instance_file_instance
        ON wf.wf_instance_file (tenant_id, instance_id, created_at)
        INCLUDE (step_instance_id, file_name, file_size, file_type, storage_path, created_by, is_active)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_wf_instance_file_step')
    CREATE INDEX IX_wf_instance_file_step
        ON wf.wf_instance_file (step_instance_id, created_at)
        WHERE is_deleted = 0 AND step_instance_id IS NOT NULL;
GO

/* =========================================================================
   7. App login rights (same as crm in dev3_17)
   ========================================================================= */
IF DATABASE_PRINCIPAL_ID(N'deevo_app') IS NULL
    THROW 51190, N'Database user deevo_app does not exist.', 1;

GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::wf TO deevo_app;
GO

/* =========================================================================
   8. Copy data from dev2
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

/* 8.1 template -> ROOT */
INSERT INTO wf.wf_template (
    id, tenant_id, business_unit_id, name, description, category, tags,
    trigger_type, trigger_config, is_active, is_deleted,
    created_at, updated_at, created_by, updated_by, deleted_at, deleted_by
)
SELECT
    s.id, s.tenant_id, u.root_id, s.name, s.description, s.category, s.tags,
    s.trigger_type, s.trigger_config, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.created_by, s.updated_by, s.deleted_at, s.deleted_by
FROM deevo_app_dev2.wf.wf_template AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM wf.wf_template AS d WHERE d.id = s.id);
PRINT CONCAT('wf_template copied: ', @@ROWCOUNT);

/* 8.2 step_def -> its template's unit (ROOT) */
INSERT INTO wf.wf_step_def (
    id, tenant_id, business_unit_id, template_id, name, description, step_type, step_order,
    performer_role, days_to_complete, is_active, is_deleted,
    created_at, updated_at, created_by, updated_by, deleted_at, deleted_by
)
SELECT
    s.id, s.tenant_id, t.business_unit_id, s.template_id, s.name, s.description, s.step_type, s.step_order,
    s.performer_role, s.days_to_complete, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.created_by, s.updated_by, s.deleted_at, s.deleted_by
FROM deevo_app_dev2.wf.wf_step_def AS s
JOIN wf.wf_template AS t ON t.id = s.template_id AND t.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM wf.wf_step_def AS d WHERE d.id = s.id);
PRINT CONCAT('wf_step_def copied: ', @@ROWCOUNT);

/* 8.3 instance -> the store of its CRM record, else MAIN */
INSERT INTO wf.wf_instance (
    id, tenant_id, business_unit_id, template_id, template_name, description, category,
    entity_type, entity_id, user_id, priority, triggered_by, status,
    current_step_order, days_to_complete, started_at, due_dt, completed_at,
    is_active, is_deleted, created_at, updated_at, created_by, updated_by, deleted_at, deleted_by
)
SELECT
    s.id, s.tenant_id, COALESCE(entity.business_unit_id, u.main_id), s.template_id, s.template_name, s.description, s.category,
    s.entity_type, s.entity_id, s.user_id, s.priority, s.triggered_by, s.status,
    s.current_step_order, s.days_to_complete, s.started_at, s.due_dt, s.completed_at,
    s.is_active, s.is_deleted, s.created_at, s.updated_at, s.created_by, s.updated_by, s.deleted_at, s.deleted_by
FROM deevo_app_dev2.wf.wf_instance AS s
JOIN #unit AS u ON u.tenant_id = s.tenant_id
OUTER APPLY (
              SELECT business_unit_id FROM crm.account     WHERE s.entity_type = 'account'     AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.contact     WHERE s.entity_type = 'contact'     AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.opportunity WHERE s.entity_type = 'opportunity' AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.task        WHERE s.entity_type = 'task'        AND id = s.entity_id AND tenant_id = s.tenant_id
    UNION ALL SELECT business_unit_id FROM crm.lead        WHERE s.entity_type = 'lead'        AND id = s.entity_id AND tenant_id = s.tenant_id
) AS entity
WHERE NOT EXISTS (SELECT 1 FROM wf.wf_instance AS d WHERE d.id = s.id);
PRINT CONCAT('wf_instance copied: ', @@ROWCOUNT);

/* 8.4 step_instance -> its instance's unit */
INSERT INTO wf.wf_step_instance (
    id, tenant_id, business_unit_id, instance_id, template_id, step_def_id, is_adhoc,
    step_order, step_name, step_type, performer_role, days_to_complete, assignee_id, status,
    description, activated_at, due_dt, completed_at, actioned_by, is_active, is_deleted,
    created_at, updated_at, created_by, updated_by, deleted_at, deleted_by
)
SELECT
    s.id, s.tenant_id, i.business_unit_id, s.instance_id, s.template_id, s.step_def_id, s.is_adhoc,
    s.step_order, s.step_name, s.step_type, s.performer_role, s.days_to_complete, s.assignee_id, s.status,
    s.description, s.activated_at, s.due_dt, s.completed_at, s.actioned_by, s.is_active, s.is_deleted,
    s.created_at, s.updated_at, s.created_by, s.updated_by, s.deleted_at, s.deleted_by
FROM deevo_app_dev2.wf.wf_step_instance AS s
JOIN wf.wf_instance AS i ON i.id = s.instance_id AND i.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM wf.wf_step_instance AS d WHERE d.id = s.id);
PRINT CONCAT('wf_step_instance copied: ', @@ROWCOUNT);

/* 8.5 comment -> its instance's unit */
INSERT INTO wf.wf_instance_comment (
    id, tenant_id, business_unit_id, instance_id, step_instance_id, comment,
    is_active, is_deleted, created_at, created_by, deleted_at, deleted_by
)
SELECT
    s.id, s.tenant_id, i.business_unit_id, s.instance_id, s.step_instance_id, s.comment,
    s.is_active, s.is_deleted, s.created_at, s.created_by, s.deleted_at, s.deleted_by
FROM deevo_app_dev2.wf.wf_instance_comment AS s
JOIN wf.wf_instance AS i ON i.id = s.instance_id AND i.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM wf.wf_instance_comment AS d WHERE d.id = s.id);
PRINT CONCAT('wf_instance_comment copied: ', @@ROWCOUNT);

/* 8.6 file -> its instance's unit */
INSERT INTO wf.wf_instance_file (
    id, tenant_id, business_unit_id, instance_id, step_instance_id,
    file_name, file_size, file_type, storage_path,
    is_active, is_deleted, created_at, created_by, deleted_at, deleted_by
)
SELECT
    s.id, s.tenant_id, i.business_unit_id, s.instance_id, s.step_instance_id,
    s.file_name, s.file_size, s.file_type, s.storage_path,
    s.is_active, s.is_deleted, s.created_at, s.created_by, s.deleted_at, s.deleted_by
FROM deevo_app_dev2.wf.wf_instance_file AS s
JOIN wf.wf_instance AS i ON i.id = s.instance_id AND i.tenant_id = s.tenant_id
WHERE NOT EXISTS (SELECT 1 FROM wf.wf_instance_file AS d WHERE d.id = s.id);
PRINT CONCAT('wf_instance_file copied: ', @@ROWCOUNT);

/* =========================================================================
   9. Validation: every dev2 row of a dev3 tenant is here; report skipped rows
   ========================================================================= */
SELECT
    src.table_name,
    src.dev2_rows,
    src.dev2_rows - src.skipped AS expected,
    dst.dev3_rows,
    src.skipped AS skipped_tenant_not_in_dev3
INTO #check
FROM (
              SELECT 'wf_template' AS table_name, COUNT(*) AS dev2_rows, SUM(IIF(u.tenant_id IS NULL, 1, 0)) AS skipped FROM deevo_app_dev2.wf.wf_template s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'wf_step_def',         COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.wf.wf_step_def         s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'wf_instance',         COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.wf.wf_instance         s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'wf_step_instance',    COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.wf.wf_step_instance    s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'wf_instance_comment', COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.wf.wf_instance_comment s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
    UNION ALL SELECT 'wf_instance_file',    COUNT(*), SUM(IIF(u.tenant_id IS NULL, 1, 0)) FROM deevo_app_dev2.wf.wf_instance_file    s LEFT JOIN #unit u ON u.tenant_id = s.tenant_id
) AS src
JOIN (
              SELECT 'wf_template' AS table_name, COUNT(*) AS dev3_rows FROM wf.wf_template
    UNION ALL SELECT 'wf_step_def',         COUNT(*) FROM wf.wf_step_def
    UNION ALL SELECT 'wf_instance',         COUNT(*) FROM wf.wf_instance
    UNION ALL SELECT 'wf_step_instance',    COUNT(*) FROM wf.wf_step_instance
    UNION ALL SELECT 'wf_instance_comment', COUNT(*) FROM wf.wf_instance_comment
    UNION ALL SELECT 'wf_instance_file',    COUNT(*) FROM wf.wf_instance_file
) AS dst ON dst.table_name = src.table_name;

SELECT * FROM #check ORDER BY table_name;

IF EXISTS (SELECT 1 FROM #check WHERE dev3_rows <> expected)
    THROW 51191, N'wf row counts differ from dev2 (see the table above). Nothing was committed.', 1;

/* Runs per store, for the record */
SELECT t.subdomain, b.code AS business_unit, COUNT(*) AS wf_instances
FROM wf.wf_instance AS i
JOIN tenant.tenant AS t ON t.id = i.tenant_id
JOIN tenant.business_unit AS b ON b.id = i.business_unit_id
GROUP BY t.subdomain, b.code
ORDER BY t.subdomain, b.code;

COMMIT TRANSACTION;
GO

/*
    Undo (dev3 only; dev2 is untouched):
        DROP TABLE wf.wf_instance_file, wf.wf_instance_comment, wf.wf_step_instance,
                   wf.wf_instance, wf.wf_step_def, wf.wf_template;
        DROP SCHEMA wf;
*/
