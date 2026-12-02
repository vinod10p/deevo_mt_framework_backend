/*
    dev3_18_crm_report_store_scope.sql
    Database: deevo_app_dev3
    Requires: dev3_11 (rpt procedures), dev3_17 (crm schema with business_unit_id),
              mtf setting SESSION_CONTEXT 'business_unit_id' (mtf/rpt/execution/connection.py)
    Design:   sql/business_unit_database_design.md (§4, §5.1)

    Makes the CRM report and lookup procedures store-aware:

      rpt.ufn_session_unit()            the session's tenant, unit, root and "all stores"
                                        flag. No row when the unit is missing, deleted or
                                        belongs to another tenant
      rpt.ufn_crm_lookup(@Category)     crm.lookup values visible in the session's unit:
                                        own unit + root; a store row hides the root row with
                                        the same (category, value)

      Owned tables (account, contact, opportunity, task, lead, note):
          session at a store  -> business_unit_id = that store
          session at the root -> every store of the tenant ("All stores", admins only)

      Changed procs (bodies otherwise identical to dev3_11):
          usp_crm_account_list, usp_crm_contact_list, usp_crm_lead_list,
          usp_crm_lead_summary, usp_crm_note_list, usp_crm_opportunity_list,
          usp_crm_task_list, usp_lookup_crm_account, usp_lookup_crm_account_group,
          usp_lookup_crm_industry, usp_lookup_crm_lead_source,
          usp_lookup_crm_opportunity_group
      Not changed: usp_crm_deal_pipeline, usp_crm_lead_analysis (fixed sample rows, no crm reads)

    Without a valid store in SESSION_CONTEXT every changed proc throws 50002 (the report API
    answers REPORT_EXECUTION_FAILED) instead of returning every store's rows. Deploy the mtf
    change first.

    Output columns are unchanged (the report engine checks them against rpt.report_column).
    A Store column needs report_column rows too; not part of this script.

    Apply as the DDL/owner login with QUOTED_IDENTIFIER ON (sqlcmd -I). Safe to rerun.
    Undo: rerun the 12 procs from dev3_11 and drop the two functions.
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* =========================================================================
   Helpers
   ========================================================================= */
CREATE OR ALTER FUNCTION rpt.ufn_session_unit()
RETURNS TABLE
AS
RETURN
    SELECT
        bu.tenant_id,
        bu.id   AS business_unit_id,
        root.id AS root_id,
        CAST(IIF(bu.id = root.id, 1, 0) AS bit) AS all_stores
    FROM tenant.business_unit AS bu
    JOIN tenant.business_unit AS root
      ON root.tenant_id = bu.tenant_id
     AND root.bu_type = 'root'
     AND root.is_deleted = 0
    WHERE bu.id = CAST(SESSION_CONTEXT(N'business_unit_id') AS varchar(26))
      AND bu.tenant_id = CAST(SESSION_CONTEXT(N'tenant_id') AS varchar(26))
      AND bu.is_deleted = 0;
GO

CREATE OR ALTER FUNCTION rpt.ufn_crm_lookup(@Category varchar(50))
RETURNS TABLE
AS
RETURN
    SELECT l.id, l.value, l.label, l.display_order
    FROM rpt.ufn_session_unit() AS s
    JOIN crm.lookup AS l
      ON l.tenant_id = s.tenant_id
     AND l.business_unit_id IN (s.business_unit_id, s.root_id)
    WHERE l.category = @Category
      AND l.is_deleted = 0
      AND l.is_active = 1
      AND NOT EXISTS (
            SELECT 1
            FROM crm.lookup AS store_row
            WHERE l.business_unit_id = s.root_id
              AND s.business_unit_id <> s.root_id
              AND store_row.tenant_id = l.tenant_id
              AND store_row.business_unit_id = s.business_unit_id
              AND store_row.category = l.category
              AND store_row.value = l.value
              AND store_row.is_deleted = 0
          );
GO

/* =========================================================================
   Report procedures
   ========================================================================= */

-- Sample criteria: {"search_text": "Apex", "type": ["customer","partner"], "group_id": "01J...", "account_owner_id": "01J..."}
CREATE OR ALTER PROCEDURE rpt.usp_crm_account_list
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @SearchText nvarchar(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@CriteriaJson, '$.search_text'))), '');
    DECLARE @GroupId    varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.group_id'), '');
    DECLARE @OwnerId    varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.account_owner_id'), '');

    DECLARE @Types TABLE (account_type varchar(30) PRIMARY KEY);
    INSERT INTO @Types (account_type)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.type') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    SELECT TOP (@MaxRows + 1)
        a.id,
        a.name,
        a.type,
        a.phone,
        a.email,
        a.website,
        a.city,
        a.state,
        a.country,
        LTRIM(RTRIM(CONCAT(u.first_name, ' ', u.last_name))) AS owner_name,
        grp.label                                            AS group_label,
        parent.name                                          AS parent_account_name,
        a.created_at
    FROM crm.account AS a
    LEFT JOIN crm.lookup AS grp
        ON grp.id = a.group_id AND grp.is_deleted = 0
    LEFT JOIN crm.account AS parent
        ON parent.id = a.parent_account_id AND parent.is_deleted = 0
    LEFT JOIN auth.tenant_user AS tu
        ON tu.id = a.account_owner_id AND tu.is_deleted = 0
    LEFT JOIN auth.app_user AS u
        ON u.id = tu.user_id AND u.is_deleted = 0
    WHERE a.tenant_id = @TenantId
      AND (@AllStores = 1 OR a.business_unit_id = @BusinessUnitId)
      AND a.is_deleted = 0
      AND (@SearchText IS NULL OR (
          a.name LIKE N'%' + @SearchText + N'%'
          OR a.email LIKE N'%' + @SearchText + N'%'
          OR a.phone LIKE N'%' + @SearchText + N'%'
          OR a.city LIKE N'%' + @SearchText + N'%'
      ))
      AND (NOT EXISTS (SELECT 1 FROM @Types) OR a.type IN (SELECT account_type FROM @Types))
      AND (@GroupId IS NULL OR a.group_id = @GroupId)
      AND (@OwnerId IS NULL OR a.account_owner_id = @OwnerId)
    ORDER BY a.created_at DESC;
END
GO

-- Sample criteria: {"search_text": "Ada", "account_id": "01J..."}
CREATE OR ALTER PROCEDURE rpt.usp_crm_contact_list
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @SearchText nvarchar(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@CriteriaJson, '$.search_text'))), '');
    DECLARE @AccountId  varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.account_id'), '');

    SELECT TOP (@MaxRows + 1)
        c.id,
        c.first_name,
        c.last_name,
        LTRIM(RTRIM(CONCAT(c.first_name, ' ', c.last_name))) AS full_name,
        c.title,
        c.email,
        c.phone,
        c.mobile,
        c.city,
        c.state,
        c.country,
        a.name AS account_name,
        c.account_id,
        c.created_at
    FROM crm.contact AS c
    INNER JOIN crm.account AS a
        ON a.id = c.account_id AND a.is_deleted = 0
    WHERE c.tenant_id = @TenantId
      AND (@AllStores = 1 OR c.business_unit_id = @BusinessUnitId)
      AND c.is_deleted = 0
      AND (@SearchText IS NULL OR (
          c.first_name LIKE N'%' + @SearchText + N'%'
          OR c.last_name LIKE N'%' + @SearchText + N'%'
          OR c.email LIKE N'%' + @SearchText + N'%'
          OR c.phone LIKE N'%' + @SearchText + N'%'
          OR a.name LIKE N'%' + @SearchText + N'%'
      ))
      AND (@AccountId IS NULL OR c.account_id = @AccountId)
    ORDER BY c.created_at DESC;
END
GO

-- Sample criteria: {"search_text": "Acme", "status": ["new","contacted"], "lead_source_id": ["01J..."],
--   "industry_id": "01J...", "owner_id": "01J...", "is_hot_only": true, "is_converted": false,
--   "created_date": {"from": "2026-01-01", "to": "2026-12-31"}}
CREATE OR ALTER PROCEDURE rpt.usp_crm_lead_list
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @SearchText   nvarchar(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@CriteriaJson, '$.search_text'))), '');
    DECLARE @IndustryId   varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.industry_id'), '');
    DECLARE @OwnerId      varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.owner_id'), '');
    DECLARE @IsHotOnly    bit           = TRY_CAST(JSON_VALUE(@CriteriaJson, '$.is_hot_only') AS bit);
    DECLARE @IsConverted  bit           = TRY_CAST(JSON_VALUE(@CriteriaJson, '$.is_converted') AS bit);
    DECLARE @CreatedFrom  date          = TRY_CAST(JSON_VALUE(@CriteriaJson, '$.created_date.from') AS date);
    DECLARE @CreatedTo    date          = TRY_CAST(JSON_VALUE(@CriteriaJson, '$.created_date.to')   AS date);

    DECLARE @Statuses TABLE (status varchar(20) PRIMARY KEY);
    INSERT INTO @Statuses (status)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.status') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    DECLARE @LeadSources TABLE (lead_source_id varchar(26) PRIMARY KEY);
    INSERT INTO @LeadSources (lead_source_id)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.lead_source_id') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    SELECT TOP (@MaxRows + 1)
        l.id,
        l.first_name,
        l.last_name,
        LTRIM(RTRIM(CONCAT(l.first_name, ' ', l.last_name))) AS full_name,
        l.company,
        l.title,
        l.email,
        l.phone,
        l.mobile,
        l.city,
        l.state,
        l.country,
        l.status,
        src.label                                             AS lead_source,
        ind.label                                             AS industry,
        LTRIM(RTRIM(CONCAT(u.first_name, ' ', u.last_name))) AS owner_name,
        l.revenue,
        l.employees,
        CAST(l.confidence AS int)                             AS confidence,
        l.is_hot,
        l.email_opt_out,
        l.is_converted,
        l.converted_at,
        l.created_at
    FROM crm.lead AS l
    LEFT JOIN crm.lookup AS src ON src.id = l.lead_source_id AND src.is_deleted = 0
    LEFT JOIN crm.lookup AS ind ON ind.id = l.industry_id AND ind.is_deleted = 0
    LEFT JOIN auth.tenant_user AS tu ON tu.id = l.owner_id AND tu.is_deleted = 0
    LEFT JOIN auth.app_user AS u ON u.id = tu.user_id AND u.is_deleted = 0
    WHERE l.tenant_id = @TenantId
      AND (@AllStores = 1 OR l.business_unit_id = @BusinessUnitId)
      AND l.is_deleted = 0
      AND (@SearchText IS NULL OR (
          l.first_name LIKE N'%' + @SearchText + N'%'
          OR l.last_name LIKE N'%' + @SearchText + N'%'
          OR l.company LIKE N'%' + @SearchText + N'%'
          OR l.email LIKE N'%' + @SearchText + N'%'
          OR l.phone LIKE N'%' + @SearchText + N'%'
      ))
      AND (NOT EXISTS (SELECT 1 FROM @Statuses) OR l.status IN (SELECT status FROM @Statuses))
      AND (NOT EXISTS (SELECT 1 FROM @LeadSources) OR l.lead_source_id IN (SELECT lead_source_id FROM @LeadSources))
      AND (@IndustryId IS NULL OR l.industry_id = @IndustryId)
      AND (@OwnerId IS NULL OR l.owner_id = @OwnerId)
      AND (ISNULL(@IsHotOnly, 0) = 0 OR l.is_hot = 1)
      AND (@IsConverted IS NULL OR l.is_converted = @IsConverted)
      AND (@CreatedFrom IS NULL OR l.created_at >= @CreatedFrom)
      AND (@CreatedTo   IS NULL OR l.created_at <  DATEADD(day, 1, @CreatedTo))
    ORDER BY l.created_at DESC;
END
GO

-- Output: status, count. Sample criteria: {"created_date": {"from": "2026-01-01", "to": "2026-12-31"}}
CREATE OR ALTER PROCEDURE rpt.usp_crm_lead_summary
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @CreatedFrom date = TRY_CAST(JSON_VALUE(@CriteriaJson, '$.created_date.from') AS date);
    DECLARE @CreatedTo   date = TRY_CAST(JSON_VALUE(@CriteriaJson, '$.created_date.to')   AS date);

    SELECT TOP (@MaxRows + 1)
        l.status,
        COUNT(*) AS [count]
    FROM crm.lead AS l
    WHERE l.tenant_id = @TenantId
      AND (@AllStores = 1 OR l.business_unit_id = @BusinessUnitId)
      AND l.is_deleted = 0
      AND (@CreatedFrom IS NULL OR l.created_at >= @CreatedFrom)
      AND (@CreatedTo   IS NULL OR l.created_at <  DATEADD(day, 1, @CreatedTo))
    GROUP BY l.status
    ORDER BY [count] DESC, l.status ASC;
END
GO

-- Sample criteria: {"search_text": "follow", "entity_type": ["account","lead"]}
CREATE OR ALTER PROCEDURE rpt.usp_crm_note_list
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @SearchText nvarchar(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@CriteriaJson, '$.search_text'))), '');

    DECLARE @EntityTypes TABLE (entity_type varchar(30) PRIMARY KEY);
    INSERT INTO @EntityTypes (entity_type)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.entity_type') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    SELECT TOP (@MaxRows + 1)
        n.id,
        CASE
            WHEN LEN(n.body) > 80 THEN LEFT(n.body, 77) + N'...'
            ELSE n.body
        END AS body_preview,
        n.body,
        n.entity_type,
        n.entity_id,
        COALESCE(
            a.name,
            LTRIM(RTRIM(CONCAT(c.first_name, ' ', c.last_name))),
            LTRIM(RTRIM(CONCAT(l.first_name, ' ', l.last_name))),
            o.name,
            t.name
        ) AS entity_name,
        LTRIM(RTRIM(CONCAT(u.first_name, ' ', u.last_name))) AS created_by_name,
        n.created_at
    FROM crm.note AS n
    LEFT JOIN crm.account AS a
        ON n.entity_type = 'account' AND a.id = n.entity_id AND a.is_deleted = 0
    LEFT JOIN crm.contact AS c
        ON n.entity_type = 'contact' AND c.id = n.entity_id AND c.is_deleted = 0
    LEFT JOIN crm.lead AS l
        ON n.entity_type = 'lead' AND l.id = n.entity_id AND l.is_deleted = 0
    LEFT JOIN crm.opportunity AS o
        ON n.entity_type = 'opportunity' AND o.id = n.entity_id AND o.is_deleted = 0
    LEFT JOIN crm.task AS t
        ON n.entity_type = 'task' AND t.id = n.entity_id AND t.is_deleted = 0
    LEFT JOIN auth.app_user AS u
        ON u.id = n.created_by AND u.is_deleted = 0
    WHERE n.tenant_id = @TenantId
      AND (@AllStores = 1 OR n.business_unit_id = @BusinessUnitId)
      AND n.is_deleted = 0
      AND (@SearchText IS NULL OR (
          n.body LIKE N'%' + @SearchText + N'%'
          OR a.name LIKE N'%' + @SearchText + N'%'
          OR c.first_name LIKE N'%' + @SearchText + N'%'
          OR c.last_name LIKE N'%' + @SearchText + N'%'
          OR l.first_name LIKE N'%' + @SearchText + N'%'
          OR l.last_name LIKE N'%' + @SearchText + N'%'
          OR o.name LIKE N'%' + @SearchText + N'%'
          OR t.name LIKE N'%' + @SearchText + N'%'
      ))
      AND (
          NOT EXISTS (SELECT 1 FROM @EntityTypes)
          OR n.entity_type IN (SELECT entity_type FROM @EntityTypes)
      )
    ORDER BY n.created_at DESC;
END
GO

-- Sample criteria: {"search_text": "HVAC", "status": ["propose","won"], "account_id": "01J...", "owner_id": "01J..."}
CREATE OR ALTER PROCEDURE rpt.usp_crm_opportunity_list
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @SearchText nvarchar(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@CriteriaJson, '$.search_text'))), '');
    DECLARE @AccountId  varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.account_id'), '');
    DECLARE @OwnerId    varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.owner_id'), '');

    DECLARE @Statuses TABLE (status varchar(20) PRIMARY KEY);
    INSERT INTO @Statuses (status)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.status') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    SELECT TOP (@MaxRows + 1)
        o.id,
        o.name,
        o.status,
        o.amount,
        o.confidence,
        o.close_date,
        o.next_step,
        a.name AS account_name,
        o.account_id,
        LTRIM(RTRIM(CONCAT(u.first_name, ' ', u.last_name))) AS owner_name,
        grp.label AS group_label,
        o.created_at
    FROM crm.opportunity AS o
    INNER JOIN crm.account AS a
        ON a.id = o.account_id AND a.is_deleted = 0
    LEFT JOIN crm.lookup AS grp
        ON grp.id = o.group_id AND grp.is_deleted = 0
    LEFT JOIN auth.tenant_user AS tu
        ON tu.id = o.owner_id AND tu.is_deleted = 0
    LEFT JOIN auth.app_user AS u
        ON u.id = tu.user_id AND u.is_deleted = 0
    WHERE o.tenant_id = @TenantId
      AND (@AllStores = 1 OR o.business_unit_id = @BusinessUnitId)
      AND o.is_deleted = 0
      AND (@SearchText IS NULL OR (
          o.name LIKE N'%' + @SearchText + N'%'
          OR o.next_step LIKE N'%' + @SearchText + N'%'
          OR a.name LIKE N'%' + @SearchText + N'%'
      ))
      AND (NOT EXISTS (SELECT 1 FROM @Statuses) OR o.status IN (SELECT status FROM @Statuses))
      AND (@AccountId IS NULL OR o.account_id = @AccountId)
      AND (@OwnerId IS NULL OR o.owner_id = @OwnerId)
    ORDER BY o.created_at DESC;
END
GO

-- Sample criteria: {"search_text": "Call", "status": ["open","hold"], "priority": ["high"], "account_id": "01J...", "owner_id": "01J..."}
CREATE OR ALTER PROCEDURE rpt.usp_crm_task_list
    @CriteriaJson nvarchar(max),
    @MaxRows      int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    IF @CriteriaJson IS NULL OR ISJSON(@CriteriaJson) = 0
        SET @CriteriaJson = N'{}';

    DECLARE @SearchText nvarchar(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@CriteriaJson, '$.search_text'))), '');
    DECLARE @AccountId  varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.account_id'), '');
    DECLARE @OwnerId    varchar(26)   = NULLIF(JSON_VALUE(@CriteriaJson, '$.owner_id'), '');

    DECLARE @Statuses TABLE (status varchar(20) PRIMARY KEY);
    INSERT INTO @Statuses (status)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.status') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    DECLARE @Priorities TABLE (priority varchar(20) PRIMARY KEY);
    INSERT INTO @Priorities (priority)
    SELECT DISTINCT j.[value]
    FROM OPENJSON(@CriteriaJson, '$.priority') AS j
    WHERE j.[value] IS NOT NULL AND j.[value] <> '';

    SELECT TOP (@MaxRows + 1)
        t.id,
        t.name,
        t.status,
        t.priority,
        t.due_date,
        a.name AS account_name,
        t.account_id,
        o.name AS opportunity_name,
        t.opportunity_id,
        LTRIM(RTRIM(CONCAT(u.first_name, ' ', u.last_name))) AS owner_name,
        t.created_at
    FROM crm.task AS t
    INNER JOIN crm.account AS a
        ON a.id = t.account_id AND a.is_deleted = 0
    LEFT JOIN crm.opportunity AS o
        ON o.id = t.opportunity_id AND o.is_deleted = 0
    LEFT JOIN auth.tenant_user AS tu
        ON tu.id = t.owner_id AND tu.is_deleted = 0
    LEFT JOIN auth.app_user AS u
        ON u.id = tu.user_id AND u.is_deleted = 0
    WHERE t.tenant_id = @TenantId
      AND (@AllStores = 1 OR t.business_unit_id = @BusinessUnitId)
      AND t.is_deleted = 0
      AND (@SearchText IS NULL OR (
          t.name LIKE N'%' + @SearchText + N'%'
          OR t.description LIKE N'%' + @SearchText + N'%'
          OR a.name LIKE N'%' + @SearchText + N'%'
          OR o.name LIKE N'%' + @SearchText + N'%'
      ))
      AND (NOT EXISTS (SELECT 1 FROM @Statuses) OR t.status IN (SELECT status FROM @Statuses))
      AND (NOT EXISTS (SELECT 1 FROM @Priorities) OR t.priority IN (SELECT priority FROM @Priorities))
      AND (@AccountId IS NULL OR t.account_id = @AccountId)
      AND (@OwnerId IS NULL OR t.owner_id = @OwnerId)
    ORDER BY t.created_at DESC;
END
GO

/* =========================================================================
   Lookup procedures (report criteria dropdowns)
   ========================================================================= */
CREATE OR ALTER PROCEDURE rpt.usp_lookup_crm_account
    @SearchText nvarchar(200) = NULL,
    @Values     nvarchar(max) = NULL,
    @MaxRows    int           = 50
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenantId varchar(26), @BusinessUnitId varchar(26), @AllStores bit;
    SELECT @TenantId = tenant_id, @BusinessUnitId = business_unit_id, @AllStores = all_stores
    FROM rpt.ufn_session_unit();
    IF @BusinessUnitId IS NULL
        THROW 50002, 'Store session context is not set.', 1;

    SELECT TOP (@MaxRows + 1)
        a.id AS value,
        a.name AS label
    FROM crm.account AS a
    WHERE a.tenant_id = @TenantId
      AND (@AllStores = 1 OR a.business_unit_id = @BusinessUnitId)
      AND a.is_deleted = 0
      AND (@SearchText IS NULL OR a.name LIKE N'%' + @SearchText + N'%')
      AND (@Values IS NULL OR a.id IN (SELECT j.[value] FROM OPENJSON(@Values) AS j))
    ORDER BY a.name;
END
GO

/* The four crm.lookup categories share one body; only the category differs. */
CREATE OR ALTER PROCEDURE rpt.usp_lookup_crm_account_group
    @SearchText nvarchar(200) = NULL,
    @Values     nvarchar(max) = NULL,
    @MaxRows    int           = 50
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM rpt.ufn_session_unit())
        THROW 50002, 'Store session context is not set.', 1;

    SELECT TOP (@MaxRows + 1)
        l.id AS value,
        l.label AS label
    FROM rpt.ufn_crm_lookup('account_group') AS l
    WHERE (@SearchText IS NULL OR l.label LIKE N'%' + @SearchText + N'%')
      AND (@Values IS NULL OR l.id IN (SELECT j.[value] FROM OPENJSON(@Values) AS j))
    ORDER BY l.display_order, l.label;
END
GO

CREATE OR ALTER PROCEDURE rpt.usp_lookup_crm_industry
    @SearchText nvarchar(200) = NULL,
    @Values     nvarchar(max) = NULL,
    @MaxRows    int           = 50
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM rpt.ufn_session_unit())
        THROW 50002, 'Store session context is not set.', 1;

    SELECT TOP (@MaxRows + 1)
        l.id AS value,
        l.label AS label
    FROM rpt.ufn_crm_lookup('industry') AS l
    WHERE (@SearchText IS NULL OR l.label LIKE N'%' + @SearchText + N'%')
      AND (@Values IS NULL OR l.id IN (SELECT j.[value] FROM OPENJSON(@Values) AS j))
    ORDER BY l.display_order, l.label;
END
GO

CREATE OR ALTER PROCEDURE rpt.usp_lookup_crm_lead_source
    @SearchText nvarchar(200) = NULL,
    @Values     nvarchar(max) = NULL,
    @MaxRows    int           = 50
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM rpt.ufn_session_unit())
        THROW 50002, 'Store session context is not set.', 1;

    SELECT TOP (@MaxRows + 1)
        l.id AS value,
        l.label AS label
    FROM rpt.ufn_crm_lookup('lead_source') AS l
    WHERE (@SearchText IS NULL OR l.label LIKE N'%' + @SearchText + N'%')
      AND (@Values IS NULL OR l.id IN (SELECT j.[value] FROM OPENJSON(@Values) AS j))
    ORDER BY l.display_order, l.label;
END
GO

CREATE OR ALTER PROCEDURE rpt.usp_lookup_crm_opportunity_group
    @SearchText nvarchar(200) = NULL,
    @Values     nvarchar(max) = NULL,
    @MaxRows    int           = 50
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM rpt.ufn_session_unit())
        THROW 50002, 'Store session context is not set.', 1;

    SELECT TOP (@MaxRows + 1)
        l.id AS value,
        l.label AS label
    FROM rpt.ufn_crm_lookup('opportunity_group') AS l
    WHERE (@SearchText IS NULL OR l.label LIKE N'%' + @SearchText + N'%')
      AND (@Values IS NULL OR l.id IN (SELECT j.[value] FROM OPENJSON(@Values) AS j))
    ORDER BY l.display_order, l.label;
END
GO
