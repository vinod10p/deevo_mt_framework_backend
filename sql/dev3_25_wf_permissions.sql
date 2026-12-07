/*
    dev3_25_wf_permissions.sql
    Database: deevo_app_dev3
    Requires: auth_rbac_seed_tenant_catalog_v1 (WF module, menu.wf_*.view), dev3_23
    Design:   deevo_wf/docs/design/wf_engine_rules.md §2.2, wf_api_spec.md §2

    Adds the two wf action permissions to the catalog, in the catalog's screen.<resource>.<action>
    style, grantable so tenant admins can put them in custom roles (Role Admin):

      screen.wf_instance.create   Start an SPO / ticket as staff
      screen.wf_instance.update   Manage others' work: reassign, set parties, cancel,
                                  act on behalf of a customer or vendor

    Grants (decided Dec 6, 2026):
      tenant_admin   both
      tenant_member  none (members start empty; e.g. a "Sales" custom role gets create,
                     a "Manager" custom role gets both)

    Safe to re-run: rows are matched by (user_scope, code) and grants by (role, permission).
    IDs are literals continuing the 01JRACMTF series.
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

BEGIN TRANSACTION;

DECLARE @R_TENANT_ADMIN varchar(26) = (
    SELECT id FROM auth.role WHERE tenant_id IS NULL AND code = 'tenant_admin' AND is_deleted = 0
);
IF @R_TENANT_ADMIN IS NULL
    THROW 52501, N'Platform role tenant_admin missing.', 1;

DECLARE @Catalog TABLE (
    id                   varchar(26)   NOT NULL PRIMARY KEY,
    code                 varchar(150)  NOT NULL,
    resource_type        varchar(20)   NOT NULL,
    resource_code        varchar(100)  NOT NULL,
    action               varchar(20)   NOT NULL,
    user_scope           varchar(20)   NOT NULL,
    description          nvarchar(300) NULL,
    module_code          varchar(50)   NOT NULL,
    resource_name        nvarchar(100) NOT NULL,
    sort_order           int           NOT NULL,
    is_tenant_grantable  bit           NOT NULL,
    admin_grant_id       varchar(26)   NULL
);

INSERT INTO @Catalog VALUES
    ('01JRACMTFPM000000000000045', 'screen.wf_instance.create', 'screen', 'wf_instance', 'create', 'tenant',
     N'Start a workflow (SPO, support ticket) as staff',
     'WF', N'Workflow', 50, 1, '01JRACMTFGA000000000000014'),
    ('01JRACMTFPM000000000000046', 'screen.wf_instance.update', 'screen', 'wf_instance', 'update', 'tenant',
     N'Manage workflows: reassign steps, set parties, cancel, act for a customer or vendor',
     'WF', N'Workflow', 50, 1, '01JRACMTFGA000000000000015');

-- keep labels in step if the rows already exist
UPDATE p
SET module_code = c.module_code,
    resource_name = c.resource_name,
    sort_order = c.sort_order,
    is_tenant_grantable = c.is_tenant_grantable,
    description = c.description,
    updated_at = SYSUTCDATETIME()
FROM auth.permission AS p
JOIN @Catalog AS c
    ON c.user_scope = p.user_scope
   AND c.code = p.code
WHERE p.is_deleted = 0
  AND (   p.module_code <> c.module_code
       OR p.resource_name <> c.resource_name
       OR p.sort_order <> c.sort_order
       OR p.is_tenant_grantable <> c.is_tenant_grantable
       OR ISNULL(p.description, N'') <> ISNULL(c.description, N''));

INSERT INTO auth.permission (
    id, code, resource_type, resource_code, action, user_scope, description,
    module_code, resource_name, sort_order, is_tenant_grantable
)
SELECT c.id, c.code, c.resource_type, c.resource_code, c.action, c.user_scope, c.description,
       c.module_code, c.resource_name, c.sort_order, c.is_tenant_grantable
FROM @Catalog AS c
WHERE NOT EXISTS (
    SELECT 1 FROM auth.permission AS p
    WHERE p.user_scope = c.user_scope AND p.code = c.code AND p.is_deleted = 0
);

-- tenant_admin gets both
INSERT INTO auth.role_permission (id, role_id, permission_id, user_scope)
SELECT c.admin_grant_id, @R_TENANT_ADMIN, p.id, 'tenant'
FROM @Catalog AS c
JOIN auth.permission AS p
    ON p.user_scope = c.user_scope AND p.code = c.code AND p.is_deleted = 0
WHERE c.admin_grant_id IS NOT NULL
  AND NOT EXISTS (
      SELECT 1 FROM auth.role_permission AS rp
      WHERE rp.role_id = @R_TENANT_ADMIN AND rp.permission_id = p.id AND rp.is_deleted = 0
  );

COMMIT TRANSACTION;
GO

/* Verify: expect two rows, both granted to tenant_admin */
SELECT p.code, p.module_code, p.resource_name, p.is_tenant_grantable,
       CASE WHEN rp.id IS NULL THEN 'no' ELSE 'yes' END AS tenant_admin_granted
FROM auth.permission AS p
LEFT JOIN auth.role_permission AS rp
    ON rp.permission_id = p.id AND rp.is_deleted = 0
   AND rp.role_id = (SELECT id FROM auth.role WHERE tenant_id IS NULL AND code = 'tenant_admin' AND is_deleted = 0)
WHERE p.code IN ('screen.wf_instance.create', 'screen.wf_instance.update') AND p.is_deleted = 0;
GO
