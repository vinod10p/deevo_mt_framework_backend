/*
    dev3_22_tenant_account_checks.sql
    Database: deevo_app_dev3
    Requires: dev3_10
    Design:   db_schema_standards.md (enum CHECKs, scoped unique keys, normalised email)

    Brings tenant.tenant_account in line with the schema standards and prepares it for
    wf (dev3_23), which references accounts on (id, tenant_id) — accounts are shared at ROOT.
      1. account_type  nvarchar(50) -> varchar(20) + CHECK (customer, vendor, employee)
      2. status        + CHECK (active, inactive, on_hold)
      3. UQ (id, business_unit_id)
      4. UQ (tenant_id, account_code) on live rows
      5. email_normalized (persisted)
      6. Indexes: (tenant_id, business_unit_id, account_type), (tenant_id, email_normalized)

    Applied to dev3 on Dec 6, 2026 (as tenant_schema_patch_v2_01_tenant_account.sql).
    Idempotent. Guards stop the script (SET NOEXEC ON) before any change that existing
    data would break. Run section 0 first and confirm the allowed value lists.
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOEXEC OFF;
GO

/* ---------- 0. Look at current data (read-only) ---------- */
SELECT [account_type], COUNT(*) AS cnt FROM [tenant].[tenant_account] GROUP BY [account_type];
SELECT [status],       COUNT(*) AS cnt FROM [tenant].[tenant_account] GROUP BY [status];

SELECT [tenant_id], [account_code], COUNT(*) AS dup_cnt      -- duplicates block step 4
  FROM [tenant].[tenant_account]
 WHERE [is_deleted] = 0
 GROUP BY [tenant_id], [account_code]
HAVING COUNT(*) > 1;

SELECT i.[name] AS existing_index, c.[name] AS column_name     -- indexes already on the table
  FROM sys.indexes i
  JOIN sys.index_columns ic ON ic.[object_id] = i.[object_id] AND ic.[index_id] = i.[index_id]
  JOIN sys.columns c        ON c.[object_id] = ic.[object_id] AND c.[column_id] = ic.[column_id]
 WHERE i.[object_id] = OBJECT_ID('tenant.tenant_account')
 ORDER BY i.[name], ic.[key_ordinal];
GO

/* ---------- 1. account_type ---------- */

-- 1a. Normalise casing / whitespace
UPDATE [tenant].[tenant_account]
   SET [account_type] = LOWER(LTRIM(RTRIM([account_type])))
 WHERE [account_type] <> LOWER(LTRIM(RTRIM([account_type]))) COLLATE Latin1_General_BIN2;
GO

-- 1b. Guard: stop if any value is outside the allowed list
IF EXISTS (SELECT 1 FROM [tenant].[tenant_account]
            WHERE [account_type] NOT IN (N'customer', N'vendor', N'employee'))
BEGIN
    RAISERROR('tenant_account.account_type has values outside (customer, vendor, employee). Fix data or extend the list in 1b and 1d. Script stopped.', 16, 1);
    SET NOEXEC ON;
END
GO

-- 1c. Type change (fails if an index uses the column — section 0 lists them)
IF EXISTS (SELECT 1 FROM sys.columns
            WHERE [object_id] = OBJECT_ID('tenant.tenant_account')
              AND [name] = 'account_type'
              AND TYPE_NAME([system_type_id]) = 'nvarchar')
    ALTER TABLE [tenant].[tenant_account] ALTER COLUMN [account_type] varchar(20) NOT NULL;
GO

-- 1d. CHECK (same values as mtf AccountType). Recreated if an earlier run created it
--     without 'employee' (first version of this script, Dec 6, 2026).
IF OBJECT_ID('tenant.CK_tenant_account_account_type', 'C') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM sys.check_constraints
                    WHERE name = 'CK_tenant_account_account_type'
                      AND parent_object_id = OBJECT_ID('tenant.tenant_account')
                      AND definition LIKE '%employee%')
    ALTER TABLE [tenant].[tenant_account] DROP CONSTRAINT [CK_tenant_account_account_type];

IF OBJECT_ID('tenant.CK_tenant_account_account_type', 'C') IS NULL
    ALTER TABLE [tenant].[tenant_account] WITH CHECK ADD CONSTRAINT [CK_tenant_account_account_type]
    CHECK ([account_type] IN ('customer', 'vendor', 'employee'));
GO

/* ---------- 2. status ---------- */

UPDATE [tenant].[tenant_account]
   SET [status] = LOWER(LTRIM(RTRIM([status])))
 WHERE [status] <> LOWER(LTRIM(RTRIM([status]))) COLLATE Latin1_General_BIN2;
GO

IF EXISTS (SELECT 1 FROM [tenant].[tenant_account]
            WHERE [status] NOT IN ('active', 'inactive', 'on_hold'))
BEGIN
    RAISERROR('tenant_account.status has values outside (active, inactive, on_hold). Fix data or extend the list in section 2. Script stopped.', 16, 1);
    SET NOEXEC ON;
END
GO

IF OBJECT_ID('tenant.CK_tenant_account_status', 'C') IS NULL
    ALTER TABLE [tenant].[tenant_account] WITH CHECK ADD CONSTRAINT [CK_tenant_account_status]
    CHECK ([status] IN ('active', 'inactive', 'on_hold'));
GO

/* ---------- 3. BU-scoped unique key (target for wf composite FKs) ---------- */
IF OBJECT_ID('tenant.UQ_tenant_account_id_bu', 'UQ') IS NULL
    ALTER TABLE [tenant].[tenant_account] ADD CONSTRAINT [UQ_tenant_account_id_bu]
    UNIQUE ([id], [business_unit_id]);
GO

/* ---------- 4. account_code unique per tenant (live rows) ---------- */
IF EXISTS (SELECT 1 FROM [tenant].[tenant_account]
            WHERE [is_deleted] = 0
            GROUP BY [tenant_id], [account_code] HAVING COUNT(*) > 1)
BEGIN
    RAISERROR('Duplicate (tenant_id, account_code) among live rows — see section 0. Script stopped.', 16, 1);
    SET NOEXEC ON;
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes
                WHERE [object_id] = OBJECT_ID('tenant.tenant_account') AND [name] = 'UQ_tenant_account_code')
    CREATE UNIQUE NONCLUSTERED INDEX [UQ_tenant_account_code]
        ON [tenant].[tenant_account] ([tenant_id], [account_code])
        WHERE [is_deleted] = 0;
GO

/* ---------- 5. email_normalized (standards §4.4 / §13) ---------- */
IF COL_LENGTH('tenant.tenant_account', 'email_normalized') IS NULL
    ALTER TABLE [tenant].[tenant_account]
        ADD [email_normalized] AS (LOWER(LTRIM(RTRIM([email])))) PERSISTED;
GO

/* ---------- 6. Indexes ---------- */
-- Customer / vendor lists per BU
IF NOT EXISTS (SELECT 1 FROM sys.indexes
                WHERE [object_id] = OBJECT_ID('tenant.tenant_account') AND [name] = 'IX_tenant_account_tenant_bu_type')
    CREATE NONCLUSTERED INDEX [IX_tenant_account_tenant_bu_type]
        ON [tenant].[tenant_account] ([tenant_id], [business_unit_id], [account_type])
        INCLUDE ([account_code], [name], [email], [status], [is_active])
        WHERE [is_deleted] = 0;

-- Inbound email -> account (ticket intake)
IF NOT EXISTS (SELECT 1 FROM sys.indexes
                WHERE [object_id] = OBJECT_ID('tenant.tenant_account') AND [name] = 'IX_tenant_account_tenant_email')
    CREATE NONCLUSTERED INDEX [IX_tenant_account_tenant_email]
        ON [tenant].[tenant_account] ([tenant_id], [email_normalized])
        INCLUDE ([business_unit_id], [account_type], [status])
        WHERE [is_deleted] = 0 AND [email] IS NOT NULL;   -- filter can't use a computed column; email NULL <=> email_normalized NULL
GO

/* ---------- 7. Verify ---------- */
SELECT c.[name], TYPE_NAME(c.[system_type_id]) AS type_name, c.[max_length], c.[is_nullable], c.[is_computed]
  FROM sys.columns c
 WHERE c.[object_id] = OBJECT_ID('tenant.tenant_account')
   AND c.[name] IN ('account_type', 'status', 'email_normalized');

SELECT [name], [type_desc] FROM sys.objects
 WHERE [parent_object_id] = OBJECT_ID('tenant.tenant_account')
   AND [name] IN ('CK_tenant_account_account_type', 'CK_tenant_account_status', 'UQ_tenant_account_id_bu');

SELECT [name], [has_filter], [filter_definition] FROM sys.indexes
 WHERE [object_id] = OBJECT_ID('tenant.tenant_account')
   AND [name] IN ('UQ_tenant_account_code', 'IX_tenant_account_tenant_bu_type', 'IX_tenant_account_tenant_email');
GO

SET NOEXEC OFF;   -- always reset, even if a guard stopped the script
GO
