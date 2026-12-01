/*
    dev3_14_business_unit_admin.sql
    Database: deevo_app_dev3
    Requires: auth RBAC catalog, platform role tenant_admin, nav menu module of ADMIN.USERS
    Prompt:   prompts/tenant/BUSINESS_UNIT_BACKEND_PROMPT.md, step 10a (decision 17)

    Lets company admins manage their business units (stores):
      * permissions (user_scope = tenant):
          api.tenant.business_unit.update   - the /tenant/business-units API
          menu.admin_business_units.view    - the Stores admin screen
      * both granted to platform tenant_admin (so every tenant's admins have them)
      * nav.screen admin_business_units + nav.menu_item ADMIN.BUSINESS_UNITS ("Stores"),
        next to ADMIN.USERS / ADMIN.PORTAL_ACCOUNTS

    rbac_fix_05_admin_member_only.sql trims tenant_admin to its three grants; if it is ever
    re-applied, run this script again afterwards.

    Apply as the DDL/owner login. Safe to rerun.
*/
USE [deevo_app_dev3];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @system varchar(26) = '01HYSTEM00000000000000000';

BEGIN TRANSACTION;

DECLARE @R_TENANT_ADMIN varchar(26) = (
    SELECT id FROM auth.role
    WHERE tenant_id IS NULL AND code = 'tenant_admin' AND is_deleted = 0
);
DECLARE @MODULE varchar(26) = (
    SELECT module_id FROM nav.menu_item WHERE code = 'ADMIN.USERS' AND is_deleted = 0
);
IF @R_TENANT_ADMIN IS NULL OR @MODULE IS NULL
    THROW 51060, N'tenant_admin or the ADMIN.USERS menu item is missing. Apply the RBAC and nav seeds first.', 1;

/* 1. Permissions */
DECLARE @Catalog TABLE (
    id             varchar(26)   NOT NULL PRIMARY KEY,
    code           varchar(150)  NOT NULL,
    resource_type  varchar(20)   NOT NULL,
    resource_code  varchar(100)  NOT NULL,
    action         varchar(20)   NOT NULL,
    description    nvarchar(300) NOT NULL,
    resource_name  nvarchar(100) NOT NULL,
    sort_order     int           NOT NULL,
    grant_id       varchar(26)   NOT NULL
);
INSERT INTO @Catalog VALUES
    ('01JRACBZPM0000000000000001', 'api.tenant.business_unit.update', 'api', 'tenant.business_unit',
     'update', N'Add and edit stores (business units)', N'Stores', 20, '01JRACBZGA0000000000000001'),
    ('01JRACBZPM0000000000000002', 'menu.admin_business_units.view', 'menu', 'admin_business_units',
     'view', N'Open Admin Stores', N'Admin Stores', 50, '01JRACBZGA0000000000000002');

INSERT INTO auth.permission (
    id, code, resource_type, resource_code, action, user_scope, description,
    module_code, resource_name, sort_order, is_tenant_grantable, created_by, updated_by
)
SELECT c.id, c.code, c.resource_type, c.resource_code, c.action, 'tenant', c.description,
       'GENERAL', c.resource_name, c.sort_order, 1, @system, @system
FROM @Catalog AS c
WHERE NOT EXISTS (
    SELECT 1 FROM auth.permission AS p
    WHERE p.user_scope = 'tenant' AND p.code = c.code AND p.is_deleted = 0
);

/* 2. Grants to platform tenant_admin */
INSERT INTO auth.role_permission (id, role_id, permission_id, user_scope, created_by, updated_by)
SELECT c.grant_id, @R_TENANT_ADMIN, p.id, 'tenant', @system, @system
FROM @Catalog AS c
JOIN auth.permission AS p
    ON p.user_scope = 'tenant' AND p.code = c.code AND p.is_deleted = 0
WHERE NOT EXISTS (
    SELECT 1 FROM auth.role_permission AS rp
    WHERE rp.role_id = @R_TENANT_ADMIN AND rp.permission_id = p.id AND rp.is_deleted = 0
);

/* 3. Menu: screen + item */
IF NOT EXISTS (SELECT 1 FROM nav.screen WHERE code = 'admin_business_units' AND is_deleted = 0)
    INSERT INTO nav.screen (id, code, name, description, user_scope, permission_code, created_by, updated_by)
    VALUES ('01JRACBZSC0000000000000001', 'admin_business_units', N'Stores',
            N'Company stores and other business units', 'tenant', 'menu.admin_business_units.view',
            @system, @system);

IF NOT EXISTS (SELECT 1 FROM nav.menu_item WHERE code = 'ADMIN.BUSINESS_UNITS' AND is_deleted = 0)
    INSERT INTO nav.menu_item (
        id, module_id, user_scope, code, item_type, label, icon, screen_id, sort_order,
        created_by, updated_by
    )
    SELECT '01JRACBZME0000000000000001', @MODULE, 'tenant', 'ADMIN.BUSINESS_UNITS', 'screen',
           N'Stores', 'store', s.id, 30, @system, @system
    FROM nav.screen AS s
    WHERE s.code = 'admin_business_units' AND s.is_deleted = 0;

COMMIT TRANSACTION;
GO
