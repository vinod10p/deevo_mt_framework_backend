/*
    dev3_23_wf_schema_v2.sql
    Database: deevo_app_dev3
    Requires: dev3_10 (ROOT + MAIN units), dev3_16 (deevo_app rights), dev3_22 (tenant_account checks)
    Design:   deevo_wf/docs/design/wf_design.md, deevo_wf/docs/design/wf_engine_rules.md
    Replaces: dev3_19_wf_schema.sql (v1 linear workflow tables)

    Drops and recreates the wf schema's tables for the v2 engine (graph routing, one active
    step, parties, audience isolation). Nothing outside schema wf is dropped or altered.
    Stops if any non-wf table has an FK into wf. dev3 held test data only (decided Dec 6, 2026).

    Business unit per table (as in business_unit_database_design.md):
      wf.wf_template, wf_step_def                 shared  -> ROOT (a store may override later;
                                                            nearest unit wins)
      wf.wf_instance                              owned   -> a store (staff: current store;
                                                            portal start: MAIN in v1)
      wf.wf_step_instance, wf_instance_party,     owned   -> their instance's store
          wf_message, wf_instance_file,
          wf_instance_event, wf_outbox
      wf.wf_reference_counter                     tenant-wide (no unit)
      wf.wf_resolver_registry                     system (tenant_id NULL allowed)

    Cross-unit links are same-TENANT keys, same as dev3_19:
      wf_instance.template_id       -> wf_template (id, tenant_id)    (store run, ROOT template)
      wf_step_instance.step_def_id  -> wf_step_def (id, tenant_id)
      account columns               -> tenant.tenant_account (id, tenant_id)  (accounts at ROOT)
    Everything inside one run is a same-UNIT key: (instance_id, business_unit_id), and
    (step_instance_id, instance_id, business_unit_id) for step links.

    Apply as the DDL/owner login with sqlcmd -I (filtered indexes need QUOTED_IDENTIFIER ON).
    Then run dev3_24_wf_seed_v1_templates.sql.

    Tables (create order)
      1  wf_resolver_registry   resolver / handler keys (not used in v1)
      2  wf_reference_counter   running numbers per tenant + prefix (TKT-1042, SPO-87)
      3  wf_template            versioned template
      4  wf_step_def            steps; routing via outcomes JSON (step_key / @previous / end)
      5  wf_instance            one running workflow
      6  wf_step_instance       one row per step execution (created on activation)
      7  wf_instance_party      customer / vendor accounts and staff roles
      8  wf_message             messages with audience + account isolation
      9  wf_instance_file       attachments, same isolation
     10  wf_instance_event      append-only timeline
     11  wf_outbox              notifications written in the same transaction
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOEXEC OFF;
GO

/* =====================================================================
   0. SAFETY CHECKS
   ===================================================================== */
DECLARE @db sysname = DB_NAME();
IF @db <> N'deevo_app_dev3'
BEGIN
    RAISERROR('Wrong database (%s). This script only runs on deevo_app_dev3. Stopped.', 16, 1, @db) WITH NOWAIT;
    SET NOEXEC ON;
END
GO

-- Stop if any table OUTSIDE wf references a wf table
IF EXISTS (SELECT 1
             FROM sys.foreign_keys fk
             JOIN sys.tables pt ON pt.[object_id] = fk.[parent_object_id]
             JOIN sys.tables rt ON rt.[object_id] = fk.[referenced_object_id]
            WHERE SCHEMA_NAME(rt.[schema_id]) = 'wf'
              AND SCHEMA_NAME(pt.[schema_id]) <> 'wf')
BEGIN
    SELECT fk.[name] AS fk_name,
           SCHEMA_NAME(pt.[schema_id]) + '.' + pt.[name] AS referencing_table,
           SCHEMA_NAME(rt.[schema_id]) + '.' + rt.[name] AS wf_table
      FROM sys.foreign_keys fk
      JOIN sys.tables pt ON pt.[object_id] = fk.[parent_object_id]
      JOIN sys.tables rt ON rt.[object_id] = fk.[referenced_object_id]
     WHERE SCHEMA_NAME(rt.[schema_id]) = 'wf'
       AND SCHEMA_NAME(pt.[schema_id]) <> 'wf';
    RAISERROR('Tables outside wf reference wf tables (listed above). Nothing dropped. Stopped.', 16, 1) WITH NOWAIT;
    SET NOEXEC ON;
END
GO

IF SCHEMA_ID('wf') IS NULL EXEC (N'CREATE SCHEMA [wf]');
GO

/* =====================================================================
   1. DROP wf TABLES (explicit list only)
   ===================================================================== */

-- 1a. Drop FKs that live ON the listed wf tables (handles circular FKs)
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'ALTER TABLE [wf].' + QUOTENAME(t.[name]) + N' DROP CONSTRAINT ' + QUOTENAME(fk.[name]) + N';' + CHAR(10)
  FROM sys.foreign_keys fk
  JOIN sys.tables t ON t.[object_id] = fk.[parent_object_id]
 WHERE SCHEMA_NAME(t.[schema_id]) = 'wf'
   AND t.[name] IN (
        -- v1 tables
        'wf_template','wf_step_def','wf_instance','wf_step_instance','wf_instance_comment','wf_instance_file',
        -- v2 tables (for re-runs)
        'wf_resolver_registry','wf_reference_counter','wf_instance_party','wf_message',
        'wf_instance_event','wf_outbox');
EXEC sys.sp_executesql @sql;
GO

-- 1b. Drop tables
DROP TABLE IF EXISTS [wf].[wf_outbox];
DROP TABLE IF EXISTS [wf].[wf_instance_event];
DROP TABLE IF EXISTS [wf].[wf_instance_file];
DROP TABLE IF EXISTS [wf].[wf_instance_comment];
DROP TABLE IF EXISTS [wf].[wf_message];
DROP TABLE IF EXISTS [wf].[wf_instance_party];
DROP TABLE IF EXISTS [wf].[wf_step_instance];
DROP TABLE IF EXISTS [wf].[wf_instance];
DROP TABLE IF EXISTS [wf].[wf_step_def];
DROP TABLE IF EXISTS [wf].[wf_template];
DROP TABLE IF EXISTS [wf].[wf_reference_counter];
DROP TABLE IF EXISTS [wf].[wf_resolver_registry];
GO


/* =====================================================================
   2. wf_resolver_registry
      System-level catalogue of resolver / handler keys implemented in code.
      tenant_id NULL = available to all tenants (standards §4.2 exception).
      Referenced by key from wf_step_def.assignee_key (source='resolver')
      and wf_step_def.handler_key; checked at template publish.
   ===================================================================== */
CREATE TABLE [wf].[wf_resolver_registry] (
    [id]              varchar(26)    NOT NULL,
    [tenant_id]       varchar(26)    NULL,
    [resolver_key]    varchar(100)   NOT NULL,   -- e.g. ticket.account_exec_of_customer, spo.vendor_from_design
    [resolver_type]   varchar(20)    NOT NULL,   -- assignee | party | handler
    [performer_role]  varchar(20)    NULL,       -- for assignee/party resolvers: what they return
    [display_name]    nvarchar(255)  NOT NULL,
    [description]     nvarchar(500)  NULL,
    [param_schema]    nvarchar(max)  NULL,       -- JSON schema of params the resolver accepts
    [is_active]       bit            NOT NULL,
    [is_deleted]      bit            NOT NULL,
    [row_version]     timestamp      NOT NULL,
    [created_at]      datetime2(3)   NOT NULL,
    [updated_at]      datetime2(3)   NOT NULL,
    [created_by]      varchar(26)    NULL,
    [updated_by]      varchar(26)    NULL,
    [deleted_at]      datetime2(3)   NULL,
    [deleted_by]      varchar(26)    NULL,
    CONSTRAINT [PK_wf_resolver_registry] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [CK_wf_resolver_registry_key_format]
        CHECK ([resolver_key] COLLATE Latin1_General_BIN2 NOT LIKE '%[^a-z0-9_.]%' AND LEN([resolver_key]) >= 3),
    CONSTRAINT [CK_wf_resolver_registry_resolver_type]
        CHECK ([resolver_type] IN ('assignee','party','handler')),
    CONSTRAINT [CK_wf_resolver_registry_performer_role]
        CHECK ([performer_role] IS NULL OR [performer_role] IN ('employee','customer','vendor')),
    CONSTRAINT [CK_wf_resolver_registry_param_schema_json]
        CHECK ([param_schema] IS NULL OR ISJSON([param_schema], OBJECT) = 1),
    CONSTRAINT [CK_wf_resolver_registry_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_resolver_registry] ADD
    CONSTRAINT [DF_wf_resolver_registry_is_active]  DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_resolver_registry_is_deleted] DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_resolver_registry_created_at] DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_resolver_registry_updated_at] DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_resolver_registry] WITH CHECK ADD
    CONSTRAINT [FK_wf_resolver_registry_tenant_id]  FOREIGN KEY ([tenant_id])  REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_resolver_registry_created_by] FOREIGN KEY ([created_by]) REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_resolver_registry_updated_by] FOREIGN KEY ([updated_by]) REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_resolver_registry_deleted_by] FOREIGN KEY ([deleted_by]) REFERENCES [auth].[app_user]([id]);
CREATE UNIQUE NONCLUSTERED INDEX [UQ_wf_resolver_registry_key]
    ON [wf].[wf_resolver_registry] ([resolver_key])
    WHERE [is_deleted] = 0;
GO


/* =====================================================================
   3. wf_reference_counter
      Human reference numbers per tenant + prefix. Allocate inside the
      instance-create transaction:
        UPDATE wf.wf_reference_counter WITH (UPDLOCK, ROWLOCK)
           SET @no = next_no, next_no = next_no + 1, updated_at = sysutcdatetime()
         WHERE tenant_id = @tenant_id AND prefix = @prefix;
        -- if @@ROWCOUNT = 0: INSERT with next_no = 2, use 1
        reference_no = CONCAT(@prefix, '-', @no)
   ===================================================================== */
CREATE TABLE [wf].[wf_reference_counter] (
    [id]           varchar(26)   NOT NULL,
    [tenant_id]    varchar(26)   NOT NULL,
    [prefix]       varchar(10)   NOT NULL,
    [next_no]      bigint        NOT NULL,
    [is_active]    bit           NOT NULL,
    [is_deleted]   bit           NOT NULL,
    [row_version]  timestamp     NOT NULL,
    [created_at]   datetime2(3)  NOT NULL,
    [updated_at]   datetime2(3)  NOT NULL,
    [created_by]   varchar(26)   NULL,
    [updated_by]   varchar(26)   NULL,
    [deleted_at]   datetime2(3)  NULL,
    [deleted_by]   varchar(26)   NULL,
    CONSTRAINT [PK_wf_reference_counter] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [UQ_wf_reference_counter_tenant_prefix] UNIQUE ([tenant_id], [prefix]),
    CONSTRAINT [CK_wf_reference_counter_prefix]
        CHECK (LEN([prefix]) >= 2 AND [prefix] COLLATE Latin1_General_BIN2 NOT LIKE '%[^A-Z0-9]%'),
    CONSTRAINT [CK_wf_reference_counter_next_no] CHECK ([next_no] >= 1),
    CONSTRAINT [CK_wf_reference_counter_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_reference_counter] ADD
    CONSTRAINT [DF_wf_reference_counter_next_no]    DEFAULT ((1))              FOR [next_no],
    CONSTRAINT [DF_wf_reference_counter_is_active]  DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_reference_counter_is_deleted] DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_reference_counter_created_at] DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_reference_counter_updated_at] DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_reference_counter] WITH CHECK ADD
    CONSTRAINT [FK_wf_reference_counter_tenant_id]  FOREIGN KEY ([tenant_id])  REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_reference_counter_created_by] FOREIGN KEY ([created_by]) REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_reference_counter_updated_by] FOREIGN KEY ([updated_by]) REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_reference_counter_deleted_by] FOREIGN KEY ([deleted_by]) REFERENCES [auth].[app_user]([id]);
GO


/* =====================================================================
   4. wf_template
      Versioned. Editing a published template creates a new draft row
      (same template_key, version_no + 1) with copied steps. Instances
      point at the exact version they started on.

      party_roles JSON (array) — roles this template uses:
      [ { "role":"customer",  "kind":"account", "account_type":"customer", "required":true },
        { "role":"vendor",    "kind":"account", "account_type":"vendor",
          "resolver":"spo.vendor_from_design" },
        { "role":"sales_rep", "kind":"user", "resolver":"spo.sales_rep_of_customer" } ]
   ===================================================================== */
CREATE TABLE [wf].[wf_template] (
    [id]                varchar(26)    NOT NULL,
    [tenant_id]         varchar(26)    NOT NULL,
    [business_unit_id]  varchar(26)    NOT NULL,
    [template_key]      varchar(50)    NOT NULL,   -- stable code used by domain modules, e.g. spo, support_ticket
    [version_no]        int            NOT NULL,
    [name]              nvarchar(255)  NOT NULL,
    [description]       nvarchar(500)  NULL,
    [category]          varchar(50)    NULL,
    [tags]              nvarchar(500)  NULL,
    [entity_type]       varchar(50)    NULL,       -- domain entity it runs on, e.g. spo.request, ticket.ticket
    [trigger_type]      varchar(20)    NOT NULL,
    [trigger_config]    nvarchar(max)  NULL,
    [reference_prefix]  varchar(10)    NOT NULL,   -- e.g. SPO, TKT
    [start_step_key]    varchar(50)    NULL,       -- required once published
    [party_roles]       nvarchar(max)  NULL,
    [status]            varchar(20)    NOT NULL,
    [published_at]      datetime2(3)   NULL,
    [published_by]      varchar(26)    NULL,
    [is_active]         bit            NOT NULL,
    [is_deleted]        bit            NOT NULL,
    [row_version]       timestamp      NOT NULL,
    [created_at]        datetime2(3)   NOT NULL,
    [updated_at]        datetime2(3)   NOT NULL,
    [created_by]        varchar(26)    NULL,
    [updated_by]        varchar(26)    NULL,
    [deleted_at]        datetime2(3)   NULL,
    [deleted_by]        varchar(26)    NULL,
    CONSTRAINT [PK_wf_template] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [UQ_wf_template_id_bu] UNIQUE ([id], [business_unit_id]),
    CONSTRAINT [UQ_wf_template_id_tenant] UNIQUE ([id], [tenant_id]),
    CONSTRAINT [CK_wf_template_template_key_format]
        CHECK (LEN([template_key]) >= 2
           AND LEFT([template_key], 1) COLLATE Latin1_General_BIN2 LIKE '[a-z]'
           AND [template_key] COLLATE Latin1_General_BIN2 NOT LIKE '%[^a-z0-9_]%'),
    CONSTRAINT [CK_wf_template_version_no] CHECK ([version_no] >= 1),
    CONSTRAINT [CK_wf_template_trigger_type]
        CHECK ([trigger_type] IN ('manual','schedule','api','email','event')),
    CONSTRAINT [CK_wf_template_trigger_config_json]
        CHECK ([trigger_config] IS NULL OR ISJSON([trigger_config], OBJECT) = 1),
    CONSTRAINT [CK_wf_template_reference_prefix]
        CHECK (LEN([reference_prefix]) >= 2 AND [reference_prefix] COLLATE Latin1_General_BIN2 NOT LIKE '%[^A-Z0-9]%'),
    CONSTRAINT [CK_wf_template_party_roles_json]
        CHECK ([party_roles] IS NULL OR ISJSON([party_roles], ARRAY) = 1),
    CONSTRAINT [CK_wf_template_status]
        CHECK ([status] IN ('draft','published','archived')),
    CONSTRAINT [CK_wf_template_published]
        CHECK ([status] = 'draft'
            OR ([published_at] IS NOT NULL AND [published_by] IS NOT NULL AND [start_step_key] IS NOT NULL)),
    CONSTRAINT [CK_wf_template_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_template] ADD
    CONSTRAINT [DF_wf_template_version_no]   DEFAULT ((1))              FOR [version_no],
    CONSTRAINT [DF_wf_template_trigger_type] DEFAULT ('manual')         FOR [trigger_type],
    CONSTRAINT [DF_wf_template_status]       DEFAULT ('draft')          FOR [status],
    CONSTRAINT [DF_wf_template_is_active]    DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_template_is_deleted]   DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_template_created_at]   DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_template_updated_at]   DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_template] WITH CHECK ADD
    CONSTRAINT [FK_wf_template_tenant_id]     FOREIGN KEY ([tenant_id])                     REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_template_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id]) REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_template_published_by]  FOREIGN KEY ([published_by])                  REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_template_created_by]    FOREIGN KEY ([created_by])                    REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_template_updated_by]    FOREIGN KEY ([updated_by])                    REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_template_deleted_by]    FOREIGN KEY ([deleted_by])                    REFERENCES [auth].[app_user]([id]);

CREATE UNIQUE NONCLUSTERED INDEX [UQ_wf_template_key_version]
    ON [wf].[wf_template] ([tenant_id], [business_unit_id], [template_key], [version_no])
    WHERE [is_deleted] = 0;

-- only one published version per key per BU
CREATE UNIQUE NONCLUSTERED INDEX [UQ_wf_template_key_published]
    ON [wf].[wf_template] ([tenant_id], [business_unit_id], [template_key])
    WHERE [status] = 'published' AND [is_deleted] = 0;

CREATE NONCLUSTERED INDEX [IX_wf_template_tenant_bu_status]
    ON [wf].[wf_template] ([tenant_id], [business_unit_id], [status])
    INCLUDE ([template_key], [version_no], [name], [category], [trigger_type], [entity_type], [is_active])
    WHERE [is_deleted] = 0;
GO


/* =====================================================================
   5. wf_step_def
      outcomes JSON (array), checked at publish:
      [ { "key":"confirm", "label":"Confirm order",
          "next":"place_po" | "@previous",          -- OR
          "end":"completed" | "rejected" | "cancelled",
          "requires_comment": false } ]
      Assignee rules:
        party    -> assignee_key = role in template.party_roles
        resolver -> assignee_key = wf_resolver_registry.resolver_key
        manual   -> picked when the step activates
      Due: due_after + due_unit; engine sets due_dt on activation.
   ===================================================================== */
CREATE TABLE [wf].[wf_step_def] (
    [id]                varchar(26)    NOT NULL,
    [tenant_id]         varchar(26)    NOT NULL,
    [business_unit_id]  varchar(26)    NOT NULL,
    [template_id]       varchar(26)    NOT NULL,
    [step_key]          varchar(50)    NOT NULL,
    [name]              nvarchar(255)  NOT NULL,
    [description]       nvarchar(500)  NULL,
    [progress_label]    nvarchar(100)  NULL,       -- what portal users see while it is not their step
    [step_type]         varchar(20)    NOT NULL,
    [step_order]        int            NOT NULL,   -- display order only
    [performer_role]    varchar(20)    NULL,
    [assignee_source]   varchar(20)    NULL,
    [assignee_key]      varchar(100)   NULL,
    [handler_key]       varchar(100)   NULL,
    [outcomes]          nvarchar(max)  NOT NULL,
    [due_after]         int            NULL,
    [due_unit]          varchar(10)    NULL,
    [is_active]         bit            NOT NULL,
    [is_deleted]        bit            NOT NULL,
    [row_version]       timestamp      NOT NULL,
    [created_at]        datetime2(3)   NOT NULL,
    [updated_at]        datetime2(3)   NOT NULL,
    [created_by]        varchar(26)    NULL,
    [updated_by]        varchar(26)    NULL,
    [deleted_at]        datetime2(3)   NULL,
    [deleted_by]        varchar(26)    NULL,
    CONSTRAINT [PK_wf_step_def] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [UQ_wf_step_def_id_bu] UNIQUE ([id], [business_unit_id]),
    CONSTRAINT [UQ_wf_step_def_id_tenant] UNIQUE ([id], [tenant_id]),
    CONSTRAINT [CK_wf_step_def_step_key_format]
        CHECK (LEN([step_key]) >= 2
           AND LEFT([step_key], 1) COLLATE Latin1_General_BIN2 LIKE '[a-z]'
           AND [step_key] COLLATE Latin1_General_BIN2 NOT LIKE '%[^a-z0-9_]%'),
    CONSTRAINT [CK_wf_step_def_step_type]
        CHECK ([step_type] IN ('task','approval','notification','automated')),
    CONSTRAINT [CK_wf_step_def_step_order] CHECK ([step_order] >= 1),
    CONSTRAINT [CK_wf_step_def_performer_role]
        CHECK ([performer_role] IS NULL OR [performer_role] IN ('employee','customer','vendor')),
    CONSTRAINT [CK_wf_step_def_performer_role_by_type]
        CHECK (([step_type] IN ('task','approval') AND [performer_role] IS NOT NULL)
            OR ([step_type] IN ('notification','automated') AND [performer_role] IS NULL)),
    CONSTRAINT [CK_wf_step_def_assignee_source]
        CHECK ([assignee_source] IS NULL OR [assignee_source] IN ('party','resolver','manual')),
    CONSTRAINT [CK_wf_step_def_assignee_by_type]
        CHECK (([step_type] IN ('task','approval') AND [assignee_source] IS NOT NULL)
            OR ([step_type] IN ('notification','automated') AND [assignee_source] IS NULL AND [assignee_key] IS NULL)),
    CONSTRAINT [CK_wf_step_def_assignee_key]
        CHECK ([assignee_source] IS NULL
            OR ([assignee_source] = 'manual' AND [assignee_key] IS NULL)
            OR ([assignee_source] IN ('party','resolver')
                AND [assignee_key] IS NOT NULL
                AND [assignee_key] COLLATE Latin1_General_BIN2 NOT LIKE '%[^a-z0-9_.]%')),
    CONSTRAINT [CK_wf_step_def_external_party]
        CHECK ([performer_role] IS NULL OR [performer_role] = 'employee' OR [assignee_source] = 'party'),
    CONSTRAINT [CK_wf_step_def_handler_key_type]
        CHECK ([handler_key] IS NULL OR [step_type] IN ('notification','automated')),
    CONSTRAINT [CK_wf_step_def_outcomes_json] CHECK (ISJSON([outcomes], ARRAY) = 1),
    CONSTRAINT [CK_wf_step_def_due_unit]  CHECK ([due_unit] IS NULL OR [due_unit] IN ('hours','days')),
    CONSTRAINT [CK_wf_step_def_due_after] CHECK ([due_after] IS NULL OR [due_after] > 0),
    CONSTRAINT [CK_wf_step_def_due_pair]
        CHECK (([due_after] IS NULL AND [due_unit] IS NULL) OR ([due_after] IS NOT NULL AND [due_unit] IS NOT NULL)),
    CONSTRAINT [CK_wf_step_def_due_by_type]
        CHECK ([step_type] IN ('task','approval') OR [due_after] IS NULL),
    CONSTRAINT [CK_wf_step_def_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_step_def] ADD
    CONSTRAINT [DF_wf_step_def_step_order] DEFAULT ((1))              FOR [step_order],
    CONSTRAINT [DF_wf_step_def_is_active]  DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_step_def_is_deleted] DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_step_def_created_at] DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_step_def_updated_at] DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_step_def] WITH CHECK ADD
    CONSTRAINT [FK_wf_step_def_template]      FOREIGN KEY ([template_id], [business_unit_id]) REFERENCES [wf].[wf_template]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_step_def_tenant_id]     FOREIGN KEY ([tenant_id])                       REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_step_def_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id])   REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_step_def_created_by]    FOREIGN KEY ([created_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_step_def_updated_by]    FOREIGN KEY ([updated_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_step_def_deleted_by]    FOREIGN KEY ([deleted_by])                      REFERENCES [auth].[app_user]([id]);

CREATE UNIQUE NONCLUSTERED INDEX [UQ_wf_step_def_template_step_key]
    ON [wf].[wf_step_def] ([tenant_id], [template_id], [step_key])
    WHERE [is_deleted] = 0;

CREATE NONCLUSTERED INDEX [IX_wf_step_def_template_order]
    ON [wf].[wf_step_def] ([tenant_id], [template_id], [step_order])
    INCLUDE ([step_key], [name], [step_type], [performer_role], [assignee_source], [due_after], [due_unit], [is_active])
    WHERE [is_deleted] = 0;
GO


/* =====================================================================
   6. wf_instance
      template_key / template_version / template_name are snapshots.
      current_step_* is NULL when the instance has ended.
      context JSON = small process variables only; business data stays
      in the domain table referenced by entity_type / entity_id.
   ===================================================================== */
CREATE TABLE [wf].[wf_instance] (
    [id]                        varchar(26)    NOT NULL,
    [tenant_id]                 varchar(26)    NOT NULL,
    [business_unit_id]          varchar(26)    NOT NULL,
    [template_id]               varchar(26)    NOT NULL,
    [template_key]              varchar(50)    NOT NULL,
    [template_version]          int            NOT NULL,
    [template_name]             nvarchar(255)  NOT NULL,
    [reference_no]              varchar(30)    NOT NULL,   -- e.g. TKT-1042
    [title]                     nvarchar(255)  NOT NULL,   -- e.g. email subject, design name
    [entity_type]               varchar(50)    NULL,
    [entity_id]                 varchar(26)    NULL,
    [priority]                  varchar(20)    NOT NULL,
    [status]                    varchar(20)    NOT NULL,
    [current_step_instance_id]  varchar(26)    NULL,
    [current_step_key]          varchar(50)    NULL,
    [context]                   nvarchar(max)  NULL,
    [trigger_source]            varchar(20)    NOT NULL,
    [triggered_by]              varchar(26)    NULL,       -- NULL for email / schedule / event
    [due_after]                 int            NULL,
    [due_unit]                  varchar(10)    NULL,
    [due_dt]                    datetime2(3)   NULL,
    [started_at]                datetime2(3)   NOT NULL,
    [completed_at]              datetime2(3)   NULL,
    [is_active]                 bit            NOT NULL,
    [is_deleted]                bit            NOT NULL,
    [row_version]               timestamp      NOT NULL,
    [created_at]                datetime2(3)   NOT NULL,
    [updated_at]                datetime2(3)   NOT NULL,
    [created_by]                varchar(26)    NULL,
    [updated_by]                varchar(26)    NULL,
    [deleted_at]                datetime2(3)   NULL,
    [deleted_by]                varchar(26)    NULL,
    CONSTRAINT [PK_wf_instance] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [UQ_wf_instance_id_bu] UNIQUE ([id], [business_unit_id]),
    CONSTRAINT [UQ_wf_instance_reference_no] UNIQUE ([tenant_id], [reference_no]),
    CONSTRAINT [CK_wf_instance_priority]
        CHECK ([priority] IN ('low','normal','high','urgent')),
    CONSTRAINT [CK_wf_instance_status]
        CHECK ([status] IN ('active','on_hold','completed','rejected','cancelled')),
    CONSTRAINT [CK_wf_instance_entity_pair]
        CHECK (([entity_type] IS NULL AND [entity_id] IS NULL) OR ([entity_type] IS NOT NULL AND [entity_id] IS NOT NULL)),
    CONSTRAINT [CK_wf_instance_completed_at]
        CHECK (([status] IN ('active','on_hold') AND [completed_at] IS NULL)
            OR ([status] IN ('completed','rejected','cancelled') AND [completed_at] IS NOT NULL)),
    CONSTRAINT [CK_wf_instance_current_step_pair]
        CHECK (([current_step_instance_id] IS NULL AND [current_step_key] IS NULL)
            OR ([current_step_instance_id] IS NOT NULL AND [current_step_key] IS NOT NULL)),
    CONSTRAINT [CK_wf_instance_current_step_ended]
        CHECK ([status] IN ('active','on_hold') OR [current_step_instance_id] IS NULL),
    CONSTRAINT [CK_wf_instance_context_json]
        CHECK ([context] IS NULL OR ISJSON([context], OBJECT) = 1),
    CONSTRAINT [CK_wf_instance_trigger_source]
        CHECK ([trigger_source] IN ('manual','schedule','api','email','event')),
    CONSTRAINT [CK_wf_instance_due_unit]  CHECK ([due_unit] IS NULL OR [due_unit] IN ('hours','days')),
    CONSTRAINT [CK_wf_instance_due_after] CHECK ([due_after] IS NULL OR [due_after] > 0),
    CONSTRAINT [CK_wf_instance_due_pair]
        CHECK (([due_after] IS NULL AND [due_unit] IS NULL) OR ([due_after] IS NOT NULL AND [due_unit] IS NOT NULL)),
    CONSTRAINT [CK_wf_instance_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_instance] ADD
    CONSTRAINT [DF_wf_instance_priority]       DEFAULT ('normal')         FOR [priority],
    CONSTRAINT [DF_wf_instance_status]         DEFAULT ('active')         FOR [status],
    CONSTRAINT [DF_wf_instance_trigger_source] DEFAULT ('manual')         FOR [trigger_source],
    CONSTRAINT [DF_wf_instance_started_at]     DEFAULT (sysutcdatetime()) FOR [started_at],
    CONSTRAINT [DF_wf_instance_is_active]      DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_instance_is_deleted]     DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_instance_created_at]     DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_instance_updated_at]     DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_instance] WITH CHECK ADD
    CONSTRAINT [FK_wf_instance_template]      FOREIGN KEY ([template_id], [tenant_id])        REFERENCES [wf].[wf_template]([id], [tenant_id]),        -- ROOT template, store run
    CONSTRAINT [FK_wf_instance_tenant_id]     FOREIGN KEY ([tenant_id])                       REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_instance_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id])   REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_instance_triggered_by]  FOREIGN KEY ([triggered_by])                    REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_created_by]    FOREIGN KEY ([created_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_updated_by]    FOREIGN KEY ([updated_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_deleted_by]    FOREIGN KEY ([deleted_by])                      REFERENCES [auth].[app_user]([id]);
-- FK_wf_instance_current_step is added after wf_step_instance (section 7)

CREATE NONCLUSTERED INDEX [IX_wf_instance_tenant_bu_status]
    ON [wf].[wf_instance] ([tenant_id], [business_unit_id], [status])
    INCLUDE ([reference_no], [title], [template_key], [priority], [current_step_key], [due_dt], [started_at], [is_active])
    WHERE [is_deleted] = 0;

CREATE NONCLUSTERED INDEX [IX_wf_instance_tenant_template]
    ON [wf].[wf_instance] ([tenant_id], [business_unit_id], [template_key], [status])
    WHERE [is_deleted] = 0;

CREATE NONCLUSTERED INDEX [IX_wf_instance_tenant_entity]
    ON [wf].[wf_instance] ([tenant_id], [entity_type], [entity_id])
    INCLUDE ([status], [reference_no])
    WHERE [is_deleted] = 0 AND [entity_id] IS NOT NULL;

CREATE NONCLUSTERED INDEX [IX_wf_instance_overdue]
    ON [wf].[wf_instance] ([tenant_id], [due_dt])
    INCLUDE ([business_unit_id], [reference_no], [title])
    WHERE [is_deleted] = 0 AND [status] = 'active' AND [due_dt] IS NOT NULL;
GO


/* =====================================================================
   7. wf_step_instance
      One row per step execution, created when the step activates.
      A loop creates another row for the same step_key with iteration_no + 1.
      outcomes / handler_key are copied from wf_step_def (or supplied for
      ad-hoc steps; ad-hoc default: [{"key":"done","label":"Done","next":"@previous"}]).
      Assignee:
        employee step         -> assignee_user_id (NULL = unassigned, needs manual pick)
        customer/vendor step  -> assignee_account_id (party account; any of its users may act)
        notification/automated-> none
   ===================================================================== */
CREATE TABLE [wf].[wf_step_instance] (
    [id]                     varchar(26)    NOT NULL,
    [tenant_id]              varchar(26)    NOT NULL,
    [business_unit_id]       varchar(26)    NOT NULL,
    [instance_id]            varchar(26)    NOT NULL,
    [seq_no]                 int            NOT NULL,   -- 1..n within the instance
    [step_def_id]            varchar(26)    NULL,       -- NULL for ad-hoc
    [is_adhoc]               bit            NOT NULL,
    [step_key]               varchar(50)    NOT NULL,
    [iteration_no]           int            NOT NULL,
    [step_name]              nvarchar(255)  NOT NULL,
    [step_type]              varchar(20)    NOT NULL,
    [performer_role]         varchar(20)    NULL,
    [assignee_user_id]       varchar(26)    NULL,
    [assignee_account_id]    varchar(26)    NULL,
    [handler_key]            varchar(100)   NULL,
    [outcomes]               nvarchar(max)  NOT NULL,
    [status]                 varchar(20)    NOT NULL,
    [outcome]                varchar(50)    NULL,
    [prev_step_instance_id]  varchar(26)    NULL,       -- step that routed here; target of "@previous"
    [due_after]              int            NULL,
    [due_unit]               varchar(10)    NULL,
    [activated_at]           datetime2(3)   NOT NULL,
    [due_dt]                 datetime2(3)   NULL,
    [completed_at]           datetime2(3)   NULL,
    [actioned_by]            varchar(26)    NULL,
    [is_active]              bit            NOT NULL,
    [is_deleted]             bit            NOT NULL,
    [row_version]            timestamp      NOT NULL,
    [created_at]             datetime2(3)   NOT NULL,
    [updated_at]             datetime2(3)   NOT NULL,
    [created_by]             varchar(26)    NULL,
    [updated_by]             varchar(26)    NULL,
    [deleted_at]             datetime2(3)   NULL,
    [deleted_by]             varchar(26)    NULL,
    CONSTRAINT [PK_wf_step_instance] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [UQ_wf_step_instance_id_instance_bu] UNIQUE ([id], [instance_id], [business_unit_id]),
    CONSTRAINT [UQ_wf_step_instance_seq] UNIQUE ([instance_id], [seq_no]),
    CONSTRAINT [CK_wf_step_instance_seq_no]       CHECK ([seq_no] >= 1),
    CONSTRAINT [CK_wf_step_instance_iteration_no] CHECK ([iteration_no] >= 1),
    CONSTRAINT [CK_wf_step_instance_adhoc]
        CHECK (([is_adhoc] = 0 AND [step_def_id] IS NOT NULL) OR ([is_adhoc] = 1 AND [step_def_id] IS NULL)),
    CONSTRAINT [CK_wf_step_instance_step_type]
        CHECK ([step_type] IN ('task','approval','notification','automated')),
    CONSTRAINT [CK_wf_step_instance_performer_role]
        CHECK ([performer_role] IS NULL OR [performer_role] IN ('employee','customer','vendor')),
    CONSTRAINT [CK_wf_step_instance_performer_role_by_type]
        CHECK (([step_type] IN ('task','approval') AND [performer_role] IS NOT NULL)
            OR ([step_type] IN ('notification','automated') AND [performer_role] IS NULL)),
    CONSTRAINT [CK_wf_step_instance_assignee]
        CHECK (([performer_role] IN ('customer','vendor') AND [assignee_account_id] IS NOT NULL)
            OR ([performer_role] = 'employee' AND [assignee_account_id] IS NULL)
            OR ([performer_role] IS NULL AND [assignee_account_id] IS NULL AND [assignee_user_id] IS NULL)),
    CONSTRAINT [CK_wf_step_instance_handler_key_type]
        CHECK ([handler_key] IS NULL OR [step_type] IN ('notification','automated')),
    CONSTRAINT [CK_wf_step_instance_outcomes_json] CHECK (ISJSON([outcomes], ARRAY) = 1),
    CONSTRAINT [CK_wf_step_instance_status]
        CHECK ([status] IN ('active','completed','skipped','cancelled')),
    CONSTRAINT [CK_wf_step_instance_outcome]
        CHECK (([status] = 'completed' AND [outcome] IS NOT NULL) OR ([status] <> 'completed' AND [outcome] IS NULL)),
    CONSTRAINT [CK_wf_step_instance_completed_at]
        CHECK (([status] = 'active' AND [completed_at] IS NULL) OR ([status] <> 'active' AND [completed_at] IS NOT NULL)),
    CONSTRAINT [CK_wf_step_instance_due_unit]  CHECK ([due_unit] IS NULL OR [due_unit] IN ('hours','days')),
    CONSTRAINT [CK_wf_step_instance_due_after] CHECK ([due_after] IS NULL OR [due_after] > 0),
    CONSTRAINT [CK_wf_step_instance_due_pair]
        CHECK (([due_after] IS NULL AND [due_unit] IS NULL) OR ([due_after] IS NOT NULL AND [due_unit] IS NOT NULL)),
    CONSTRAINT [CK_wf_step_instance_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_step_instance] ADD
    CONSTRAINT [DF_wf_step_instance_is_adhoc]      DEFAULT ((0))              FOR [is_adhoc],
    CONSTRAINT [DF_wf_step_instance_iteration_no]  DEFAULT ((1))              FOR [iteration_no],
    CONSTRAINT [DF_wf_step_instance_status]        DEFAULT ('active')         FOR [status],
    CONSTRAINT [DF_wf_step_instance_activated_at]  DEFAULT (sysutcdatetime()) FOR [activated_at],
    CONSTRAINT [DF_wf_step_instance_is_active]     DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_step_instance_is_deleted]    DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_step_instance_created_at]    DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_step_instance_updated_at]    DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_step_instance] WITH CHECK ADD
    CONSTRAINT [FK_wf_step_instance_instance]         FOREIGN KEY ([instance_id], [business_unit_id])  REFERENCES [wf].[wf_instance]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_step_instance_step_def]         FOREIGN KEY ([step_def_id], [tenant_id])         REFERENCES [wf].[wf_step_def]([id], [tenant_id]),        -- ROOT step def
    CONSTRAINT [FK_wf_step_instance_prev]             FOREIGN KEY ([prev_step_instance_id], [instance_id], [business_unit_id])
                                                                                                         REFERENCES [wf].[wf_step_instance]([id], [instance_id], [business_unit_id]),
    CONSTRAINT [FK_wf_step_instance_assignee_user]    FOREIGN KEY ([assignee_user_id])                 REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_step_instance_assignee_account] FOREIGN KEY ([assignee_account_id], [tenant_id]) REFERENCES [tenant].[tenant_account]([id], [tenant_id]),
    CONSTRAINT [FK_wf_step_instance_actioned_by]      FOREIGN KEY ([actioned_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_step_instance_tenant_id]        FOREIGN KEY ([tenant_id])                        REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_step_instance_business_unit]    FOREIGN KEY ([business_unit_id], [tenant_id])    REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_step_instance_created_by]       FOREIGN KEY ([created_by])                       REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_step_instance_updated_by]       FOREIGN KEY ([updated_by])                       REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_step_instance_deleted_by]       FOREIGN KEY ([deleted_by])                       REFERENCES [auth].[app_user]([id]);

-- v1 rule: at most one active step per instance
CREATE UNIQUE NONCLUSTERED INDEX [UQ_wf_step_instance_one_active]
    ON [wf].[wf_step_instance] ([instance_id])
    WHERE [status] = 'active' AND [is_deleted] = 0;

-- Staff inbox: "waiting on me"
CREATE NONCLUSTERED INDEX [IX_wf_step_instance_assignee_user]
    ON [wf].[wf_step_instance] ([tenant_id], [assignee_user_id], [status])
    INCLUDE ([business_unit_id], [instance_id], [step_key], [step_name], [step_type], [due_dt], [activated_at])
    WHERE [is_deleted] = 0 AND [assignee_user_id] IS NOT NULL;

-- Customer / vendor portal: "waiting on our company"
CREATE NONCLUSTERED INDEX [IX_wf_step_instance_assignee_account]
    ON [wf].[wf_step_instance] ([tenant_id], [assignee_account_id], [status])
    INCLUDE ([business_unit_id], [instance_id], [step_key], [step_name], [step_type], [due_dt], [activated_at])
    WHERE [is_deleted] = 0 AND [assignee_account_id] IS NOT NULL;

-- Unassigned staff steps per BU
CREATE NONCLUSTERED INDEX [IX_wf_step_instance_unassigned]
    ON [wf].[wf_step_instance] ([tenant_id], [business_unit_id], [activated_at])
    INCLUDE ([instance_id], [step_key], [step_name], [due_dt])
    WHERE [is_deleted] = 0 AND [status] = 'active' AND [performer_role] = 'employee' AND [assignee_user_id] IS NULL;

-- Overdue steps
CREATE NONCLUSTERED INDEX [IX_wf_step_instance_overdue]
    ON [wf].[wf_step_instance] ([tenant_id], [due_dt])
    INCLUDE ([business_unit_id], [instance_id], [assignee_user_id], [assignee_account_id])
    WHERE [is_deleted] = 0 AND [status] = 'active' AND [due_dt] IS NOT NULL;
GO

-- Current step must belong to the same instance
ALTER TABLE [wf].[wf_instance] WITH CHECK ADD
    CONSTRAINT [FK_wf_instance_current_step]
        FOREIGN KEY ([current_step_instance_id], [id], [business_unit_id])
        REFERENCES [wf].[wf_step_instance]([id], [instance_id], [business_unit_id]);
GO


/* =====================================================================
   8. wf_instance_party
      Who is involved. kind='account' -> customer/vendor company
      (tenant_account), kind='user' -> staff (app_user).
      One row per role per instance, except 'watcher' (many).
      Replacing a party (e.g. new vendor) = soft-delete old row, insert new.
   ===================================================================== */
CREATE TABLE [wf].[wf_instance_party] (
    [id]                varchar(26)    NOT NULL,
    [tenant_id]         varchar(26)    NOT NULL,
    [business_unit_id]  varchar(26)    NOT NULL,
    [instance_id]       varchar(26)    NOT NULL,
    [party_role]        varchar(30)    NOT NULL,   -- customer, vendor, sales_rep, account_exec, manager, programmer, watcher
    [party_kind]        varchar(10)    NOT NULL,   -- account | user
    [account_id]        varchar(26)    NULL,
    [user_id]           varchar(26)    NULL,
    [is_active]         bit            NOT NULL,
    [is_deleted]        bit            NOT NULL,
    [row_version]       timestamp      NOT NULL,
    [created_at]        datetime2(3)   NOT NULL,
    [updated_at]        datetime2(3)   NOT NULL,
    [created_by]        varchar(26)    NULL,
    [updated_by]        varchar(26)    NULL,
    [deleted_at]        datetime2(3)   NULL,
    [deleted_by]        varchar(26)    NULL,
    CONSTRAINT [PK_wf_instance_party] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [CK_wf_instance_party_role_format]
        CHECK (LEN([party_role]) >= 2 AND [party_role] COLLATE Latin1_General_BIN2 NOT LIKE '%[^a-z0-9_]%'),
    CONSTRAINT [CK_wf_instance_party_kind]
        CHECK (([party_kind] = 'account' AND [account_id] IS NOT NULL AND [user_id] IS NULL)
            OR ([party_kind] = 'user'    AND [user_id] IS NOT NULL    AND [account_id] IS NULL)),
    CONSTRAINT [CK_wf_instance_party_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_instance_party] ADD
    CONSTRAINT [DF_wf_instance_party_is_active]  DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_instance_party_is_deleted] DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_instance_party_created_at] DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_instance_party_updated_at] DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_instance_party] WITH CHECK ADD
    CONSTRAINT [FK_wf_instance_party_instance]      FOREIGN KEY ([instance_id], [business_unit_id]) REFERENCES [wf].[wf_instance]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_instance_party_account]       FOREIGN KEY ([account_id], [tenant_id])         REFERENCES [tenant].[tenant_account]([id], [tenant_id]),
    CONSTRAINT [FK_wf_instance_party_user_id]       FOREIGN KEY ([user_id])                         REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_party_tenant_id]     FOREIGN KEY ([tenant_id])                       REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_instance_party_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id])   REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_instance_party_created_by]    FOREIGN KEY ([created_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_party_updated_by]    FOREIGN KEY ([updated_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_party_deleted_by]    FOREIGN KEY ([deleted_by])                      REFERENCES [auth].[app_user]([id]);

CREATE UNIQUE NONCLUSTERED INDEX [UQ_wf_instance_party_role]
    ON [wf].[wf_instance_party] ([instance_id], [party_role])
    WHERE [is_deleted] = 0 AND [party_role] <> 'watcher';

-- "My tickets" for staff roles (AE / manager / programmer / sales_rep)
CREATE NONCLUSTERED INDEX [IX_wf_instance_party_user]
    ON [wf].[wf_instance_party] ([tenant_id], [user_id], [party_role])
    INCLUDE ([instance_id], [business_unit_id])
    WHERE [is_deleted] = 0 AND [user_id] IS NOT NULL;

-- "All open items for customer X / vendor Y"
CREATE NONCLUSTERED INDEX [IX_wf_instance_party_account]
    ON [wf].[wf_instance_party] ([tenant_id], [account_id], [party_role])
    INCLUDE ([instance_id], [business_unit_id])
    WHERE [is_deleted] = 0 AND [account_id] IS NOT NULL;

CREATE NONCLUSTERED INDEX [IX_wf_instance_party_instance]
    ON [wf].[wf_instance_party] ([instance_id])
    INCLUDE ([party_role], [party_kind], [account_id], [user_id])
    WHERE [is_deleted] = 0;
GO


/* =====================================================================
   9. wf_message  (replaces wf_instance_comment)
      audience: internal = staff only; customer = staff + customer party;
                vendor = staff + vendor party.
      A customer never sees vendor messages and vice versa. Relays are new
      rows pointing at the source via relayed_from_message_id.
      Append-only: no updated_at / updated_by.
   ===================================================================== */
CREATE TABLE [wf].[wf_message] (
    [id]                       varchar(26)    NOT NULL,
    [tenant_id]                varchar(26)    NOT NULL,
    [business_unit_id]         varchar(26)    NOT NULL,
    [instance_id]              varchar(26)    NOT NULL,
    [step_instance_id]         varchar(26)    NULL,
    [audience]                 varchar(20)    NOT NULL,
    [audience_account_id]      varchar(26)    NULL,       -- customer/vendor account the message is shared with
    [direction]                varchar(20)    NOT NULL,   -- inbound (from party) | outbound (to party) | internal
    [channel]                  varchar(20)    NOT NULL,   -- portal | email | system
    [subject]                  nvarchar(255)  NULL,
    [body]                     nvarchar(max)  NOT NULL,
    [body_format]              varchar(10)    NOT NULL,   -- text | html
    [sender_email]             varchar(255)   NULL,       -- inbound email from unknown sender (created_by NULL)
    [email_message_id]         varchar(500)   NULL,       -- RFC 5322 Message-ID, for reply threading
    [relayed_from_message_id]  varchar(26)    NULL,
    [is_active]                bit            NOT NULL,
    [is_deleted]               bit            NOT NULL,
    [row_version]              timestamp      NOT NULL,
    [created_at]               datetime2(3)   NOT NULL,
    [created_by]               varchar(26)    NULL,
    [deleted_at]               datetime2(3)   NULL,
    [deleted_by]               varchar(26)    NULL,
    CONSTRAINT [PK_wf_message] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [UQ_wf_message_id_instance] UNIQUE ([id], [instance_id]),
    CONSTRAINT [CK_wf_message_audience]    CHECK ([audience] IN ('internal','customer','vendor')),
    CONSTRAINT [CK_wf_message_audience_account]
        CHECK (([audience] = 'internal' AND [audience_account_id] IS NULL)
            OR ([audience] IN ('customer','vendor') AND [audience_account_id] IS NOT NULL)),
    CONSTRAINT [CK_wf_message_direction]   CHECK ([direction] IN ('inbound','outbound','internal')),
    CONSTRAINT [CK_wf_message_channel]     CHECK ([channel] IN ('portal','email','system')),
    CONSTRAINT [CK_wf_message_body_format] CHECK ([body_format] IN ('text','html')),
    CONSTRAINT [CK_wf_message_internal]
        CHECK (([audience] = 'internal' AND [direction] = 'internal')
            OR ([audience] IN ('customer','vendor') AND [direction] IN ('inbound','outbound'))),
    CONSTRAINT [CK_wf_message_sender]
        CHECK ([created_by] IS NOT NULL OR [sender_email] IS NOT NULL OR [channel] = 'system'),
    CONSTRAINT [CK_wf_message_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_message] ADD
    CONSTRAINT [DF_wf_message_audience]    DEFAULT ('internal')       FOR [audience],
    CONSTRAINT [DF_wf_message_direction]   DEFAULT ('internal')       FOR [direction],
    CONSTRAINT [DF_wf_message_channel]     DEFAULT ('portal')         FOR [channel],
    CONSTRAINT [DF_wf_message_body_format] DEFAULT ('text')           FOR [body_format],
    CONSTRAINT [DF_wf_message_is_active]   DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_message_is_deleted]  DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_message_created_at]  DEFAULT (sysutcdatetime()) FOR [created_at];
ALTER TABLE [wf].[wf_message] WITH CHECK ADD
    CONSTRAINT [FK_wf_message_instance]      FOREIGN KEY ([instance_id], [business_unit_id]) REFERENCES [wf].[wf_instance]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_message_step_instance] FOREIGN KEY ([step_instance_id], [instance_id], [business_unit_id])
                                                                                               REFERENCES [wf].[wf_step_instance]([id], [instance_id], [business_unit_id]),
    CONSTRAINT [FK_wf_message_relayed_from]  FOREIGN KEY ([relayed_from_message_id], [instance_id])
                                                                                               REFERENCES [wf].[wf_message]([id], [instance_id]),
    CONSTRAINT [FK_wf_message_audience_account] FOREIGN KEY ([audience_account_id], [tenant_id]) REFERENCES [tenant].[tenant_account]([id], [tenant_id]),
    CONSTRAINT [FK_wf_message_tenant_id]     FOREIGN KEY ([tenant_id])                       REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_message_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id])   REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_message_created_by]    FOREIGN KEY ([created_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_message_deleted_by]    FOREIGN KEY ([deleted_by])                      REFERENCES [auth].[app_user]([id]);

-- Thread view, filtered by audience for portal users
CREATE NONCLUSTERED INDEX [IX_wf_message_instance_audience]
    ON [wf].[wf_message] ([instance_id], [audience], [audience_account_id], [created_at])
    INCLUDE ([step_instance_id], [direction], [channel], [subject], [created_by], [sender_email])
    WHERE [is_deleted] = 0;

-- Inbound email reply -> find the thread
CREATE NONCLUSTERED INDEX [IX_wf_message_email_message_id]
    ON [wf].[wf_message] ([tenant_id], [email_message_id])
    INCLUDE ([instance_id], [audience])
    WHERE [is_deleted] = 0 AND [email_message_id] IS NOT NULL;
GO


/* =====================================================================
   10. wf_instance_file
       Same audience rules as wf_message. Optional link to the message it
       was attached to. Append-only.
   ===================================================================== */
CREATE TABLE [wf].[wf_instance_file] (
    [id]                varchar(26)    NOT NULL,
    [tenant_id]         varchar(26)    NOT NULL,
    [business_unit_id]  varchar(26)    NOT NULL,
    [instance_id]       varchar(26)    NOT NULL,
    [step_instance_id]  varchar(26)    NULL,
    [message_id]        varchar(26)    NULL,
    [audience]          varchar(20)    NOT NULL,
    [audience_account_id] varchar(26)  NULL,
    [file_name]         nvarchar(255)  NOT NULL,
    [file_size]         bigint         NOT NULL,
    [file_type]         varchar(100)   NOT NULL,
    [storage_path]      varchar(500)   NOT NULL,
    [is_active]         bit            NOT NULL,
    [is_deleted]        bit            NOT NULL,
    [row_version]       timestamp      NOT NULL,
    [created_at]        datetime2(3)   NOT NULL,
    [created_by]        varchar(26)    NULL,
    [deleted_at]        datetime2(3)   NULL,
    [deleted_by]        varchar(26)    NULL,
    CONSTRAINT [PK_wf_instance_file] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [CK_wf_instance_file_audience] CHECK ([audience] IN ('internal','customer','vendor')),
    CONSTRAINT [CK_wf_instance_file_audience_account]
        CHECK (([audience] = 'internal' AND [audience_account_id] IS NULL)
            OR ([audience] IN ('customer','vendor') AND [audience_account_id] IS NOT NULL)),
    CONSTRAINT [CK_wf_instance_file_size]     CHECK ([file_size] > 0),
    CONSTRAINT [CK_wf_instance_file_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_instance_file] ADD
    CONSTRAINT [DF_wf_instance_file_audience]   DEFAULT ('internal')       FOR [audience],
    CONSTRAINT [DF_wf_instance_file_is_active]  DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_instance_file_is_deleted] DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_instance_file_created_at] DEFAULT (sysutcdatetime()) FOR [created_at];
ALTER TABLE [wf].[wf_instance_file] WITH CHECK ADD
    CONSTRAINT [FK_wf_instance_file_instance]      FOREIGN KEY ([instance_id], [business_unit_id]) REFERENCES [wf].[wf_instance]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_instance_file_step_instance] FOREIGN KEY ([step_instance_id], [instance_id], [business_unit_id])
                                                                                                     REFERENCES [wf].[wf_step_instance]([id], [instance_id], [business_unit_id]),
    CONSTRAINT [FK_wf_instance_file_message]       FOREIGN KEY ([message_id], [instance_id])       REFERENCES [wf].[wf_message]([id], [instance_id]),
    CONSTRAINT [FK_wf_instance_file_audience_account] FOREIGN KEY ([audience_account_id], [tenant_id]) REFERENCES [tenant].[tenant_account]([id], [tenant_id]),
    CONSTRAINT [FK_wf_instance_file_tenant_id]     FOREIGN KEY ([tenant_id])                       REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_instance_file_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id])   REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_instance_file_created_by]    FOREIGN KEY ([created_by])                      REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_instance_file_deleted_by]    FOREIGN KEY ([deleted_by])                      REFERENCES [auth].[app_user]([id]);

CREATE NONCLUSTERED INDEX [IX_wf_instance_file_instance_audience]
    ON [wf].[wf_instance_file] ([instance_id], [audience], [audience_account_id], [created_at])
    INCLUDE ([step_instance_id], [message_id], [file_name], [file_size], [file_type], [storage_path], [created_by])
    WHERE [is_deleted] = 0;

CREATE NONCLUSTERED INDEX [IX_wf_instance_file_message]
    ON [wf].[wf_instance_file] ([message_id])
    WHERE [is_deleted] = 0 AND [message_id] IS NOT NULL;
GO


/* =====================================================================
   11. wf_instance_event
       Append-only timeline (like audit.audit_log: never updated, never
       deleted — no soft-delete / row_version columns).
       payload JSON examples:
         step_completed : {"outcome":"query","next":"handle_query"}
         step_assigned  : {"from_user_id":null,"to_user_id":"01J..."}
         party_set      : {"role":"vendor","account_id":"01J..."}
   ===================================================================== */
CREATE TABLE [wf].[wf_instance_event] (
    [id]                varchar(26)    NOT NULL,
    [tenant_id]         varchar(26)    NOT NULL,
    [business_unit_id]  varchar(26)    NOT NULL,
    [instance_id]       varchar(26)    NOT NULL,
    [step_instance_id]  varchar(26)    NULL,
    [event_type]        varchar(30)    NOT NULL,
    [step_key]          varchar(50)    NULL,
    [payload]           nvarchar(max)  NULL,
    [created_at]        datetime2(3)   NOT NULL,
    [created_by]        varchar(26)    NULL,       -- NULL = system
    CONSTRAINT [PK_wf_instance_event] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [CK_wf_instance_event_event_type]
        CHECK ([event_type] IN ('instance_started','instance_status_changed','instance_completed',
                                'step_activated','step_completed','step_skipped','step_cancelled',
                                'step_assigned','step_due_changed',
                                'party_set','party_removed',
                                'message_added','file_added','context_changed')),
    CONSTRAINT [CK_wf_instance_event_payload_json]
        CHECK ([payload] IS NULL OR ISJSON([payload], OBJECT) = 1)
);
ALTER TABLE [wf].[wf_instance_event] ADD
    CONSTRAINT [DF_wf_instance_event_created_at] DEFAULT (sysutcdatetime()) FOR [created_at];
ALTER TABLE [wf].[wf_instance_event] WITH CHECK ADD
    CONSTRAINT [FK_wf_instance_event_instance]      FOREIGN KEY ([instance_id], [business_unit_id]) REFERENCES [wf].[wf_instance]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_instance_event_step_instance] FOREIGN KEY ([step_instance_id], [instance_id], [business_unit_id])
                                                                                                      REFERENCES [wf].[wf_step_instance]([id], [instance_id], [business_unit_id]),
    CONSTRAINT [FK_wf_instance_event_tenant_id]     FOREIGN KEY ([tenant_id])                       REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_instance_event_business_unit] FOREIGN KEY ([business_unit_id], [tenant_id])   REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_instance_event_created_by]    FOREIGN KEY ([created_by])                      REFERENCES [auth].[app_user]([id]);

CREATE NONCLUSTERED INDEX [IX_wf_instance_event_instance]
    ON [wf].[wf_instance_event] ([instance_id], [created_at])
    INCLUDE ([step_instance_id], [event_type], [step_key], [created_by]);
GO


/* =====================================================================
   12. wf_outbox
       Written in the same transaction as the state change, sent at once
       by a worker (signalled in-process; polling is only the fallback).
       Worker claim:
         status='pending' AND next_attempt_at <= now
         OR status='processing' AND locked_until < now   (crashed worker)
       Retry: back to 'pending' with later next_attempt_at;
       'failed' = gave up after max attempts.
   ===================================================================== */
CREATE TABLE [wf].[wf_outbox] (
    [id]                    varchar(26)     NOT NULL,
    [tenant_id]             varchar(26)     NOT NULL,
    [business_unit_id]      varchar(26)     NOT NULL,
    [instance_id]           varchar(26)     NULL,
    [step_instance_id]      varchar(26)     NULL,
    [message_id]            varchar(26)     NULL,
    [channel]               varchar(20)     NOT NULL,   -- email | in_app
    [template_key]          varchar(100)    NOT NULL,   -- notification template, e.g. wf.step_assigned
    [recipient_user_id]     varchar(26)     NULL,
    [recipient_account_id]  varchar(26)     NULL,
    [recipient_email]       varchar(255)    NULL,
    [payload]               nvarchar(max)   NOT NULL,
    [status]                varchar(20)     NOT NULL,
    [attempt_count]         int             NOT NULL,
    [next_attempt_at]       datetime2(3)    NOT NULL,
    [locked_until]          datetime2(3)    NULL,
    [sent_at]               datetime2(3)    NULL,
    [last_error]            nvarchar(1000)  NULL,
    [is_active]             bit             NOT NULL,
    [is_deleted]            bit             NOT NULL,
    [row_version]           timestamp       NOT NULL,
    [created_at]            datetime2(3)    NOT NULL,
    [updated_at]            datetime2(3)    NOT NULL,
    [created_by]            varchar(26)     NULL,
    [updated_by]            varchar(26)     NULL,
    [deleted_at]            datetime2(3)    NULL,
    [deleted_by]            varchar(26)     NULL,
    CONSTRAINT [PK_wf_outbox] PRIMARY KEY CLUSTERED ([id]),
    CONSTRAINT [CK_wf_outbox_channel] CHECK ([channel] IN ('email','in_app')),
    CONSTRAINT [CK_wf_outbox_status]  CHECK ([status] IN ('pending','processing','sent','failed','cancelled')),
    CONSTRAINT [CK_wf_outbox_recipient]
        CHECK ([recipient_user_id] IS NOT NULL OR [recipient_account_id] IS NOT NULL OR [recipient_email] IS NOT NULL),
    CONSTRAINT [CK_wf_outbox_payload_json] CHECK (ISJSON([payload], OBJECT) = 1),
    CONSTRAINT [CK_wf_outbox_attempt_count] CHECK ([attempt_count] >= 0),
    CONSTRAINT [CK_wf_outbox_sent_at]
        CHECK (([status] = 'sent' AND [sent_at] IS NOT NULL) OR ([status] <> 'sent' AND [sent_at] IS NULL)),
    CONSTRAINT [CK_wf_outbox_deleted]
        CHECK ([is_deleted] = 0 OR ([deleted_at] IS NOT NULL AND [deleted_by] IS NOT NULL))
);
ALTER TABLE [wf].[wf_outbox] ADD
    CONSTRAINT [DF_wf_outbox_status]          DEFAULT ('pending')        FOR [status],
    CONSTRAINT [DF_wf_outbox_attempt_count]   DEFAULT ((0))              FOR [attempt_count],
    CONSTRAINT [DF_wf_outbox_next_attempt_at] DEFAULT (sysutcdatetime()) FOR [next_attempt_at],
    CONSTRAINT [DF_wf_outbox_is_active]       DEFAULT ((1))              FOR [is_active],
    CONSTRAINT [DF_wf_outbox_is_deleted]      DEFAULT ((0))              FOR [is_deleted],
    CONSTRAINT [DF_wf_outbox_created_at]      DEFAULT (sysutcdatetime()) FOR [created_at],
    CONSTRAINT [DF_wf_outbox_updated_at]      DEFAULT (sysutcdatetime()) FOR [updated_at];
ALTER TABLE [wf].[wf_outbox] WITH CHECK ADD
    CONSTRAINT [FK_wf_outbox_instance]          FOREIGN KEY ([instance_id], [business_unit_id])  REFERENCES [wf].[wf_instance]([id], [business_unit_id]),
    CONSTRAINT [FK_wf_outbox_step_instance]     FOREIGN KEY ([step_instance_id], [instance_id], [business_unit_id])
                                                                                                    REFERENCES [wf].[wf_step_instance]([id], [instance_id], [business_unit_id]),
    CONSTRAINT [FK_wf_outbox_message]           FOREIGN KEY ([message_id], [instance_id])        REFERENCES [wf].[wf_message]([id], [instance_id]),
    CONSTRAINT [FK_wf_outbox_recipient_user]    FOREIGN KEY ([recipient_user_id])                REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_outbox_recipient_account] FOREIGN KEY ([recipient_account_id], [tenant_id]) REFERENCES [tenant].[tenant_account]([id], [tenant_id]),
    CONSTRAINT [FK_wf_outbox_tenant_id]         FOREIGN KEY ([tenant_id])                        REFERENCES [tenant].[tenant]([id]),
    CONSTRAINT [FK_wf_outbox_business_unit]     FOREIGN KEY ([business_unit_id], [tenant_id])    REFERENCES [tenant].[business_unit]([id], [tenant_id]),
    CONSTRAINT [FK_wf_outbox_created_by]        FOREIGN KEY ([created_by])                       REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_outbox_updated_by]        FOREIGN KEY ([updated_by])                       REFERENCES [auth].[app_user]([id]),
    CONSTRAINT [FK_wf_outbox_deleted_by]        FOREIGN KEY ([deleted_by])                       REFERENCES [auth].[app_user]([id]);

-- Worker queue (cross-tenant by design)
CREATE NONCLUSTERED INDEX [IX_wf_outbox_queue]
    ON [wf].[wf_outbox] ([status], [next_attempt_at])
    INCLUDE ([tenant_id], [locked_until], [attempt_count])
    WHERE [is_deleted] = 0 AND [status] IN ('pending','processing');

CREATE NONCLUSTERED INDEX [IX_wf_outbox_instance]
    ON [wf].[wf_outbox] ([instance_id], [created_at])
    INCLUDE ([channel], [template_key], [status])
    WHERE [is_deleted] = 0 AND [instance_id] IS NOT NULL;
GO


/* =====================================================================
   13. Rights for the application login (as dev3_19)
   ===================================================================== */
IF DATABASE_PRINCIPAL_ID(N'deevo_app') IS NULL
    THROW 51230, N'Database user deevo_app does not exist.', 1;

GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::wf TO deevo_app;
GO


/* =====================================================================
   14. VERIFY
   ===================================================================== */
SELECT t.[name] AS table_name,
       (SELECT COUNT(*) FROM sys.columns c WHERE c.[object_id] = t.[object_id])                                   AS columns,
       (SELECT COUNT(*) FROM sys.foreign_keys f WHERE f.[parent_object_id] = t.[object_id])                       AS fks,
       (SELECT COUNT(*) FROM sys.check_constraints k WHERE k.[parent_object_id] = t.[object_id])                  AS checks,
       (SELECT COUNT(*) FROM sys.indexes i WHERE i.[object_id] = t.[object_id] AND i.[index_id] > 0)              AS indexes
  FROM sys.tables t
 WHERE SCHEMA_NAME(t.[schema_id]) = 'wf'
 ORDER BY t.[name];
GO

SET NOEXEC OFF;
GO
