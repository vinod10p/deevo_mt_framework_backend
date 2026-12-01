/*
    dev3_16_store_access.sql
    Database: deevo_app_dev3
    Requires: dev3_10 (root + MAIN per tenant), dev3_12 (custom roles at stores)
    Decision: BUSINESS_UNIT_BACKEND_PROMPT.md, decisions 21-27, step 11 (Nov 28, 2026)

    Store access becomes an explicit list per staff member, separate from roles:

      1. New table auth.tenant_user_business_unit: one row per (staff membership, store) the
         member may log in to. Tenant admins need no rows: they reach every store.
      2. Backfill: every live staff membership gets the stores it can use today - the stores
         where it holds a live tenant role, plus its default store (else MAIN). A NULL
         default store is set to MAIN.
      3. Roles become tenant-level: staff assignments of roles that are NOT tenant-wide are
         moved from their store to the tenant's root, so they apply in every store the member
         can access. This reverses dev3_12. A member holding the same role at several stores
         keeps one root row; the others are retired. Deleted tenants are left as they are.

    Pre-check: the script stops before changing anything if a member holds DIFFERENT roles at
    different stores, because moving those roles to the root would widen their access.

    Every role change is logged in auth.user_role_tenant_level_log (undo SQL at the end).
    Grants: deevo_app already has SELECT / INSERT / UPDATE / DELETE on schema auth, which
    covers the new table; the script checks it instead of granting.

    Apply as the DDL/owner login. Safe to rerun: a second run finds nothing to add or move.
*/
USE [deevo_app_dev3];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;  -- filtered indexes need it; sqlcmd defaults to OFF
GO

/* 0. Pre-check: no member may hold different role sets at different stores. */
IF EXISTS (
    SELECT 1
    FROM auth.user_role AS a
    JOIN tenant.tenant AS t ON t.id = a.tenant_id AND t.is_deleted = 0
    JOIN auth.role AS r ON r.id = a.role_id AND r.is_tenant_wide = 0
    JOIN tenant.business_unit AS a_unit ON a_unit.id = a.business_unit_id AND a_unit.bu_type <> 'root'
    JOIN auth.user_role AS b
        ON b.tenant_id = a.tenant_id
       AND b.user_id = a.user_id
       AND b.business_unit_id <> a.business_unit_id
       AND b.user_scope = 'tenant'
       AND b.account_id IS NULL
       AND b.is_deleted = 0
    JOIN tenant.business_unit AS b_unit ON b_unit.id = b.business_unit_id AND b_unit.bu_type <> 'root'
    WHERE a.user_scope = 'tenant'
      AND a.account_id IS NULL
      AND a.is_deleted = 0
      AND NOT EXISTS (
          SELECT 1
          FROM auth.user_role AS c
          WHERE c.tenant_id = a.tenant_id
            AND c.user_id = a.user_id
            AND c.role_id = a.role_id
            AND c.business_unit_id = b.business_unit_id
            AND c.account_id IS NULL
            AND c.is_deleted = 0
      )
)
    THROW 51080, N'A member holds different roles at different stores; moving them to the root would widen access. Resolve those members first.', 1;
GO

/* 1. The access table. */
IF OBJECT_ID(N'auth.tenant_user_business_unit', N'U') IS NULL
BEGIN
    CREATE TABLE auth.tenant_user_business_unit (
        id               varchar(26)  NOT NULL CONSTRAINT PK_tenant_user_business_unit PRIMARY KEY,
        tenant_id        varchar(26)  NOT NULL
            CONSTRAINT FK_tenant_user_business_unit_tenant_id REFERENCES tenant.tenant (id),
        business_unit_id varchar(26)  NOT NULL,
        tenant_user_id   varchar(26)  NOT NULL
            CONSTRAINT FK_tenant_user_business_unit_tenant_user REFERENCES auth.tenant_user (id),
        is_active        bit          NOT NULL CONSTRAINT DF_tenant_user_business_unit_is_active DEFAULT (1),
        is_deleted       bit          NOT NULL CONSTRAINT DF_tenant_user_business_unit_is_deleted DEFAULT (0),
        row_version      rowversion   NOT NULL,
        created_at       datetime2(3) NOT NULL CONSTRAINT DF_tenant_user_business_unit_created_at DEFAULT (sysutcdatetime()),
        updated_at       datetime2(3) NOT NULL CONSTRAINT DF_tenant_user_business_unit_updated_at DEFAULT (sysutcdatetime()),
        created_by       varchar(26)  NULL
            CONSTRAINT FK_tenant_user_business_unit_created_by REFERENCES auth.app_user (id),
        updated_by       varchar(26)  NULL
            CONSTRAINT FK_tenant_user_business_unit_updated_by REFERENCES auth.app_user (id),
        deleted_at       datetime2(3) NULL,
        deleted_by       varchar(26)  NULL
            CONSTRAINT FK_tenant_user_business_unit_deleted_by REFERENCES auth.app_user (id),
        CONSTRAINT FK_tenant_user_business_unit_business_unit
            FOREIGN KEY (business_unit_id, tenant_id)
            REFERENCES tenant.business_unit (id, tenant_id),
        CONSTRAINT CK_tenant_user_business_unit_deleted
            CHECK (is_deleted = 0 OR (deleted_at IS NOT NULL AND deleted_by IS NOT NULL))
    );
END;
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UQ_tenant_user_business_unit'
               AND object_id = OBJECT_ID(N'auth.tenant_user_business_unit'))
    CREATE UNIQUE INDEX UQ_tenant_user_business_unit
        ON auth.tenant_user_business_unit (tenant_user_id, business_unit_id)
        WHERE is_deleted = 0;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_tenant_user_business_unit_unit'
               AND object_id = OBJECT_ID(N'auth.tenant_user_business_unit'))
    CREATE INDEX IX_tenant_user_business_unit_unit
        ON auth.tenant_user_business_unit (tenant_id, business_unit_id)
        INCLUDE (tenant_user_id, is_active)
        WHERE is_deleted = 0;
GO

IF OBJECT_ID(N'auth.user_role_tenant_level_log', N'U') IS NULL
BEGIN
    CREATE TABLE auth.user_role_tenant_level_log (
        user_role_id          varchar(26)  NOT NULL CONSTRAINT PK_user_role_tenant_level_log PRIMARY KEY,
        tenant_id             varchar(26)  NOT NULL,
        user_id               varchar(26)  NOT NULL,
        role_id               varchar(26)  NOT NULL,
        from_business_unit_id varchar(26)  NOT NULL,
        to_business_unit_id   varchar(26)  NOT NULL,
        action                varchar(10)  NOT NULL
            CONSTRAINT CK_user_role_tenant_level_log_action CHECK (action IN ('moved', 'retired')),
        changed_at            datetime2(3) NOT NULL
            CONSTRAINT DF_user_role_tenant_level_log_changed_at DEFAULT SYSUTCDATETIME()
    );
END;
GO

DECLARE @system_user varchar(26) = '01HYSTEM00000000000000000';
DECLARE @now datetime2(3) = SYSUTCDATETIME();

BEGIN TRANSACTION;

/* 2a. Live staff memberships and their MAIN store. */
SELECT
    tu.id        AS tenant_user_id,
    tu.tenant_id,
    tu.user_id,
    tu.default_business_unit_id,
    main_store.id AS main_store_id
INTO #members
FROM auth.tenant_user AS tu
JOIN tenant.tenant AS t ON t.id = tu.tenant_id AND t.is_deleted = 0
OUTER APPLY (
    SELECT TOP (1) s.id
    FROM tenant.business_unit AS s
    WHERE s.tenant_id = tu.tenant_id
      AND s.bu_type = 'store'
      AND s.code = 'MAIN'
      AND s.is_active = 1
      AND s.is_deleted = 0
    ORDER BY s.sort_order, s.created_at
) AS main_store
WHERE tu.is_deleted = 0;

/* 2b. A NULL default store becomes MAIN. */
UPDATE tu
SET default_business_unit_id = m.main_store_id,
    updated_at = @now,
    updated_by = @system_user
FROM auth.tenant_user AS tu
JOIN #members AS m ON m.tenant_user_id = tu.id
WHERE tu.default_business_unit_id IS NULL
  AND m.main_store_id IS NOT NULL;

DECLARE @defaults_set int = @@ROWCOUNT;

/* 2c. Stores each member can use today: where they hold a live tenant role, plus their default store. */
SELECT DISTINCT m.tenant_user_id, m.tenant_id, unit.id AS business_unit_id
INTO #access
FROM #members AS m
JOIN auth.user_role AS ur
    ON ur.tenant_id = m.tenant_id
   AND ur.user_id = m.user_id
   AND ur.user_scope = 'tenant'
   AND ur.account_id IS NULL
   AND ur.is_deleted = 0
JOIN tenant.business_unit AS unit
    ON unit.id = ur.business_unit_id
   AND unit.bu_type <> 'root'
   AND unit.is_deleted = 0
UNION
SELECT m.tenant_user_id, m.tenant_id, unit.id
FROM #members AS m
JOIN auth.tenant_user AS tu ON tu.id = m.tenant_user_id
JOIN tenant.business_unit AS unit
    ON unit.id = tu.default_business_unit_id
   AND unit.tenant_id = m.tenant_id
   AND unit.bu_type <> 'root'
   AND unit.is_deleted = 0;

/* Deterministic ULID-shaped ids, so a rerun finds the same rows (prefix 01JSAC = store access). */
INSERT INTO auth.tenant_user_business_unit (
    id, tenant_id, business_unit_id, tenant_user_id, created_by, updated_by
)
SELECT
    LEFT('01JSAC' + CONVERT(varchar(64),
        HASHBYTES('SHA2_256', CONCAT(N'store-access|', a.tenant_user_id, N'|', a.business_unit_id)), 2), 26),
    a.tenant_id, a.business_unit_id, a.tenant_user_id, @system_user, @system_user
FROM #access AS a
WHERE NOT EXISTS (
    SELECT 1
    FROM auth.tenant_user_business_unit AS existing
    WHERE existing.tenant_user_id = a.tenant_user_id
      AND existing.business_unit_id = a.business_unit_id
      AND existing.is_deleted = 0
);

DECLARE @access_added int = @@ROWCOUNT;

/* 3a. Store-held staff assignments of roles that are not tenant-wide: move one per role to the root. */
SELECT
    ur.id               AS user_role_id,
    ur.tenant_id,
    ur.user_id,
    ur.role_id,
    ur.business_unit_id AS from_business_unit_id,
    root_unit.id        AS to_business_unit_id,
    CASE
        WHEN EXISTS (
            SELECT 1
            FROM auth.user_role AS held
            WHERE held.tenant_id = ur.tenant_id
              AND held.user_id = ur.user_id
              AND held.role_id = ur.role_id
              AND held.account_id IS NULL
              AND held.business_unit_id = root_unit.id
              AND held.is_deleted = 0
        ) THEN 'retired'
        WHEN ROW_NUMBER() OVER (
            PARTITION BY ur.tenant_id, ur.user_id, ur.role_id
            ORDER BY ur.created_at, ur.id
        ) > 1 THEN 'retired'
        ELSE 'moved'
    END AS action
INTO #changes
FROM auth.user_role AS ur
JOIN auth.role AS r ON r.id = ur.role_id AND r.is_tenant_wide = 0
JOIN tenant.business_unit AS store_unit
    ON store_unit.id = ur.business_unit_id
   AND store_unit.bu_type <> 'root'
JOIN tenant.business_unit AS root_unit
    ON root_unit.tenant_id = ur.tenant_id
   AND root_unit.bu_type = 'root'
   AND root_unit.is_deleted = 0
JOIN tenant.tenant AS t ON t.id = ur.tenant_id AND t.is_deleted = 0
WHERE ur.user_scope = 'tenant'
  AND ur.account_id IS NULL
  AND ur.is_deleted = 0;

/* 3b. Apply. */
UPDATE ur
SET business_unit_id = ch.to_business_unit_id,
    updated_at = @now,
    updated_by = @system_user
FROM auth.user_role AS ur
JOIN #changes AS ch ON ch.user_role_id = ur.id AND ch.action = 'moved';

UPDATE ur
SET is_active = 0,
    is_deleted = 1,
    deleted_at = @now,
    deleted_by = @system_user,
    updated_at = @now,
    updated_by = @system_user
FROM auth.user_role AS ur
JOIN #changes AS ch ON ch.user_role_id = ur.id AND ch.action = 'retired';

INSERT INTO auth.user_role_tenant_level_log (
    user_role_id, tenant_id, user_id, role_id,
    from_business_unit_id, to_business_unit_id, action, changed_at
)
SELECT user_role_id, tenant_id, user_id, role_id,
       from_business_unit_id, to_business_unit_id, action, @now
FROM #changes;

COMMIT TRANSACTION;

/* 4. Report. */
SELECT
    @access_added AS access_rows_added,
    @defaults_set AS default_stores_set,
    (SELECT COUNT(*) FROM #changes WHERE action = 'moved')   AS roles_moved_to_root,
    (SELECT COUNT(*) FROM #changes WHERE action = 'retired') AS duplicate_roles_retired;

SELECT m.tenant_user_id, m.tenant_id
FROM #members AS m
WHERE NOT EXISTS (
    SELECT 1 FROM auth.tenant_user_business_unit AS a
    WHERE a.tenant_user_id = m.tenant_user_id AND a.is_deleted = 0
);  -- members with no store (no default store and no active MAIN): fix by hand

DROP TABLE #changes;
DROP TABLE #access;
DROP TABLE #members;
GO

/* 5. The app login can use the new table (schema-level rights on auth). */
IF DATABASE_PRINCIPAL_ID('deevo_app') IS NOT NULL
BEGIN
    EXECUTE AS USER = 'deevo_app';
    DECLARE @can_read int = HAS_PERMS_BY_NAME('auth.tenant_user_business_unit', 'OBJECT', 'SELECT');
    DECLARE @can_insert int = HAS_PERMS_BY_NAME('auth.tenant_user_business_unit', 'OBJECT', 'INSERT');
    DECLARE @can_update int = HAS_PERMS_BY_NAME('auth.tenant_user_business_unit', 'OBJECT', 'UPDATE');
    REVERT;
    IF @can_read = 0 OR @can_insert = 0 OR @can_update = 0
        THROW 51081, N'deevo_app cannot read or write auth.tenant_user_business_unit; grant it on schema auth.', 1;
    SELECT 'deevo_app can use auth.tenant_user_business_unit' AS grant_check;
END;
GO

/*
    Undo (run by hand as the owner login, inside a transaction):

    -- Put moved roles back at their store, and revive retired ones.
    UPDATE ur SET business_unit_id = log.from_business_unit_id, updated_at = SYSUTCDATETIME()
    FROM auth.user_role AS ur
    JOIN auth.user_role_tenant_level_log AS log ON log.user_role_id = ur.id AND log.action = 'moved';

    UPDATE ur SET is_active = 1, is_deleted = 0, deleted_at = NULL, deleted_by = NULL,
                  updated_at = SYSUTCDATETIME()
    FROM auth.user_role AS ur
    JOIN auth.user_role_tenant_level_log AS log ON log.user_role_id = ur.id AND log.action = 'retired';

    DELETE FROM auth.user_role_tenant_level_log;

    -- Store access rows (only if the app no longer uses them).
    DROP TABLE auth.tenant_user_business_unit;
*/
