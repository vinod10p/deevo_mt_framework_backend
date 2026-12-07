/*
    dev3_24_wf_seed_v1_templates.sql
    Database: deevo_app_dev3
    Requires: dev3_23_wf_schema_v2.sql
    Design:   deevo_wf/docs/design/wf_engine_rules.md (v1 scope, section 0)

    Seeds the two v1 workflows for one tenant, at the tenant's ROOT unit (templates are
    shared; instances run in stores):
      wf_reference_counter   SPO, TKT
      wf_template            spo             Special Order (SPO)        9 steps
                             support_ticket  Software Support Ticket    9 steps
      wf_step_def            outcomes, party assignment, due times, progress labels

    v1 shape: published version 1, trigger_type 'api' with {"portal_start": true},
    party roles set by people (no resolvers, no watchers), customer is the only required role.

    Set @tenant_subdomain in section 1. Re-runnable: counters and templates that already
    exist for the tenant are skipped. One transaction; any error rolls everything back.

    Outcome JSON keys (engine contract):
      key, label           required
      next | end           exactly one; next = step_key or "@previous"
      requires_comment     optional, default false
      requires_parties     optional array of party roles that must be set first
*/
USE [deevo_app_dev3];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ---------------------------------------------------------------------
   Find your IDs (run these first, then fill in section 1):

   SELECT TOP (20) * FROM tenant.tenant;
   SELECT TOP (20) * FROM tenant.business_unit;
   SELECT TOP (20) * FROM auth.app_user;
   --------------------------------------------------------------------- */


/* =====================================================================
   0. Helper: ULID generator (temp procedure, gone when session ends)
      48-bit ms timestamp + 80 random bits, Crockford base32, 26 chars.
   ===================================================================== */
IF OBJECT_ID('tempdb..#new_ulid') IS NOT NULL DROP PROCEDURE #new_ulid;
GO
CREATE PROCEDURE #new_ulid @id varchar(26) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @a  char(32) = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
    DECLARE @ms bigint   = DATEDIFF_BIG(MILLISECOND, '1970-01-01', SYSUTCDATETIME());
    DECLARE @s  varchar(26) = '', @i int = 0;

    WHILE @i < 10                         -- timestamp, most significant first
    BEGIN
        SET @s  = SUBSTRING(@a, CAST(@ms % 32 AS int) + 1, 1) + @s;
        SET @ms = @ms / 32;
        SET @i += 1;
    END;

    SET @i = 0;
    WHILE @i < 16                         -- randomness
    BEGIN
        SET @s += SUBSTRING(@a, ABS(CHECKSUM(NEWID())) % 32 + 1, 1);
        SET @i += 1;
    END;

    SET @id = @s;
END;
GO


/* =====================================================================
   1..5  SEED (one batch, one transaction)
   ===================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;

/* ---------- 1. SET THIS ---------- */
DECLARE @tenant_subdomain varchar(100) = 'lg';
DECLARE @system_user_id   varchar(26)  = '01HYSTEM00000000000000000';  -- created_by / published_by

/* ---------- look up tenant and ROOT unit ---------- */
DECLARE @tenant_id varchar(26) = (SELECT id FROM tenant.tenant WHERE subdomain = @tenant_subdomain);
DECLARE @root_bu_id varchar(26) =
    (SELECT id FROM tenant.business_unit
      WHERE tenant_id = @tenant_id AND bu_type = 'root' AND is_deleted = 0);
DECLARE @admin_user_id varchar(26) = @system_user_id;

IF @tenant_id IS NULL
    THROW 52401, 'Tenant not found for @tenant_subdomain.', 1;
IF @root_bu_id IS NULL
    THROW 52402, 'Tenant has no live ROOT business unit (run dev3_10).', 1;
IF NOT EXISTS (SELECT 1 FROM auth.app_user WHERE id = @admin_user_id)
    THROW 52403, '@system_user_id not found in auth.app_user.', 1;

DECLARE @now datetime2(3) = SYSUTCDATETIME();
DECLARE @id  varchar(26);

-- allow re-running in the same SSMS session
DROP TABLE IF EXISTS #tpl;
DROP TABLE IF EXISTS #step;
DROP TABLE IF EXISTS #label;

BEGIN TRANSACTION;

/* ---------- 2. Reference counters ---------- */
IF NOT EXISTS (SELECT 1 FROM wf.wf_reference_counter WHERE tenant_id = @tenant_id AND prefix = 'SPO')
BEGIN
    EXEC #new_ulid @id OUTPUT;
    INSERT INTO wf.wf_reference_counter (id, tenant_id, prefix, next_no, created_at, updated_at, created_by, updated_by)
    VALUES (@id, @tenant_id, 'SPO', 1, @now, @now, @admin_user_id, @admin_user_id);
END;

IF NOT EXISTS (SELECT 1 FROM wf.wf_reference_counter WHERE tenant_id = @tenant_id AND prefix = 'TKT')
BEGIN
    EXEC #new_ulid @id OUTPUT;
    INSERT INTO wf.wf_reference_counter (id, tenant_id, prefix, next_no, created_at, updated_at, created_by, updated_by)
    VALUES (@id, @tenant_id, 'TKT', 1, @now, @now, @admin_user_id, @admin_user_id);
END;

/* ---------- 3. Templates ---------- */
CREATE TABLE #tpl (
    id               varchar(26)   NULL,
    template_key     varchar(50)   NOT NULL,
    name             nvarchar(255) NOT NULL,
    description      nvarchar(500) NULL,
    category         varchar(50)   NULL,
    entity_type      varchar(50)   NULL,
    trigger_type     varchar(20)   NOT NULL,
    trigger_config   nvarchar(max) NULL,
    reference_prefix varchar(10)   NOT NULL,
    start_step_key   varchar(50)   NOT NULL,
    party_roles      nvarchar(max) NOT NULL
);

INSERT INTO #tpl (template_key, name, description, category, entity_type, trigger_type, trigger_config,
                  reference_prefix, start_step_key, party_roles)
VALUES
('spo', N'Special Order (SPO)',
 N'Customer design -> vendor quote -> customer price with margin -> query loop -> confirm or cancel -> PO, receive, ship.',
 'sales', 'spo.request', 'api', N'{"portal_start":true}', 'SPO', 'review_request',
 N'[
   {"role":"customer",  "kind":"account", "account_type":"customer", "required":true},
   {"role":"vendor",    "kind":"account", "account_type":"vendor",   "required":false},
   {"role":"sales_rep", "kind":"user",                               "required":false}
 ]'),
('support_ticket', N'Software Support Ticket',
 N'Customer email -> triage -> manager decision (free, chargeable, won''t do) -> estimate and customer approval when chargeable -> develop, review, deliver.',
 'support', 'ticket.ticket', 'api', N'{"portal_start":true}', 'TKT', 'triage',
 N'[
   {"role":"customer",     "kind":"account", "account_type":"customer", "required":true},
   {"role":"account_exec", "kind":"user",                               "required":false},
   {"role":"manager",      "kind":"user",                               "required":false},
   {"role":"programmer",   "kind":"user",                               "required":false}
 ]');

-- skip templates already seeded in this BU
DELETE t
  FROM #tpl t
 WHERE EXISTS (SELECT 1 FROM wf.wf_template x
                WHERE x.tenant_id = @tenant_id AND x.business_unit_id = @root_bu_id
                  AND x.template_key = t.template_key AND x.is_deleted = 0);

WHILE EXISTS (SELECT 1 FROM #tpl WHERE id IS NULL)
BEGIN
    EXEC #new_ulid @id OUTPUT;
    UPDATE TOP (1) #tpl SET id = @id WHERE id IS NULL;
END;

INSERT INTO wf.wf_template
       (id, tenant_id, business_unit_id, template_key, version_no, name, description, category, tags,
        entity_type, trigger_type, trigger_config, reference_prefix, start_step_key, party_roles,
        status, published_at, published_by, created_at, updated_at, created_by, updated_by)
SELECT t.id, @tenant_id, @root_bu_id, t.template_key, 1, t.name, t.description, t.category, NULL,
       t.entity_type, t.trigger_type, t.trigger_config, t.reference_prefix, t.start_step_key, t.party_roles,
       'published', @now, @admin_user_id, @now, @now, @admin_user_id, @admin_user_id
  FROM #tpl t;

/* ---------- 4. Steps ---------- */
CREATE TABLE #step (
    id              varchar(26)   NULL,
    template_key    varchar(50)   NOT NULL,
    step_order      int           NOT NULL,
    step_key        varchar(50)   NOT NULL,
    name            nvarchar(255) NOT NULL,
    description     nvarchar(500) NULL,
    step_type       varchar(20)   NOT NULL,
    performer_role  varchar(20)   NULL,
    assignee_source varchar(20)   NULL,
    assignee_key    varchar(100)  NULL,
    due_after       int           NULL,
    due_unit        varchar(10)   NULL,
    outcomes        nvarchar(max) NOT NULL
);

/* ----- SPO ----- */
INSERT INTO #step (template_key, step_order, step_key, name, description, step_type, performer_role,
                   assignee_source, assignee_key, due_after, due_unit, outcomes) VALUES
('spo', 1, 'review_request', N'Review request', N'Check the design and confirm the vendor.',
 'task', 'employee', 'party', 'sales_rep', 1, 'days',
 N'[{"key":"proceed","label":"Send to vendor","next":"vendor_quote","requires_parties":["vendor"]},
    {"key":"decline","label":"Decline request","end":"rejected","requires_comment":true}]'),

('spo', 2, 'vendor_quote', N'Vendor quote', N'Vendor quotes the design or answers a relayed question.',
 'task', 'vendor', 'party', 'vendor', 3, 'days',
 N'[{"key":"quoted","label":"Submit quote","next":"price_quote"},
    {"key":"vendor_declined","label":"Cannot make this","next":"review_request","requires_comment":true}]'),

('spo', 3, 'price_quote', N'Price quote', N'Add margin and send the price to the customer.',
 'task', 'employee', 'party', 'sales_rep', 1, 'days',
 N'[{"key":"sent","label":"Send to customer","next":"customer_review"}]'),

('spo', 4, 'customer_review', N'Customer review', N'Customer confirms, asks a question, or cancels.',
 'approval', 'customer', 'party', 'customer', 7, 'days',
 N'[{"key":"confirm","label":"Confirm order","next":"place_po"},
    {"key":"query","label":"Ask a question","next":"handle_query","requires_comment":true},
    {"key":"cancel","label":"Cancel","end":"cancelled","requires_comment":true}]'),

('spo', 5, 'handle_query', N'Handle query', N'Answer the customer directly, or relay the question to the vendor.',
 'task', 'employee', 'party', 'sales_rep', 1, 'days',
 N'[{"key":"ask_vendor","label":"Ask vendor","next":"vendor_quote","requires_comment":true},
    {"key":"answer_customer","label":"Answer customer","next":"customer_review","requires_comment":true}]'),

('spo', 6, 'place_po', N'Place PO', N'Place the purchase order with the vendor.',
 'task', 'employee', 'party', 'sales_rep', 1, 'days',
 N'[{"key":"placed","label":"PO placed","next":"vendor_fulfil"}]'),

('spo', 7, 'vendor_fulfil', N'Vendor fulfilment', N'Vendor makes the item and ships it to the tenant.',
 'task', 'vendor', 'party', 'vendor', 21, 'days',
 N'[{"key":"shipped","label":"Shipped to tenant","next":"receive_item"}]'),

('spo', 8, 'receive_item', N'Receive item', N'Receive and check the item.',
 'task', 'employee', 'party', 'sales_rep', 2, 'days',
 N'[{"key":"received","label":"Received OK","next":"ship_customer"},
    {"key":"qc_failed","label":"QC failed","next":"vendor_fulfil","requires_comment":true}]'),

('spo', 9, 'ship_customer', N'Ship to customer', N'Ship the item to the customer.',
 'task', 'employee', 'party', 'sales_rep', 2, 'days',
 N'[{"key":"shipped","label":"Shipped to customer","end":"completed"}]');

/* ----- Support ticket ----- */
INSERT INTO #step (template_key, step_order, step_key, name, description, step_type, performer_role,
                   assignee_source, assignee_key, due_after, due_unit, outcomes) VALUES
('support_ticket', 1, 'triage', N'Triage', N'Answer directly, send to the manager, or ask the customer for information.',
 'task', 'employee', 'party', 'account_exec', 4, 'hours',
 N'[{"key":"send_to_manager","label":"Send to manager","next":"manager_review"},
    {"key":"answered","label":"Answered, close","end":"completed","requires_comment":true},
    {"key":"need_info","label":"Ask customer","next":"customer_info","requires_comment":true}]'),

('support_ticket', 2, 'customer_info', N'Customer information', N'Customer replies with the requested information; returns to the step that asked.',
 'task', 'customer', 'party', 'customer', 3, 'days',
 N'[{"key":"replied","label":"Reply","next":"@previous","requires_comment":true}]'),

('support_ticket', 3, 'manager_review', N'Manager review', N'Decide free, chargeable or won''t do, and assign the programmer.',
 'approval', 'employee', 'party', 'manager', 1, 'days',
 N'[{"key":"do_free","label":"Do it (no charge)","next":"develop","requires_parties":["programmer"]},
    {"key":"chargeable","label":"Chargeable","next":"estimate","requires_parties":["programmer"]},
    {"key":"wont_do","label":"Won''t do","end":"rejected","requires_comment":true},
    {"key":"need_info","label":"Ask customer","next":"customer_info","requires_comment":true}]'),

('support_ticket', 4, 'estimate', N'Estimate', N'Programmer estimates the work.',
 'task', 'employee', 'party', 'programmer', 1, 'days',
 N'[{"key":"estimated","label":"Estimate done","next":"price_quote","requires_comment":true}]'),

('support_ticket', 5, 'price_quote', N'Price quote', N'Turn the estimate into a price for the customer.',
 'task', 'employee', 'party', 'account_exec', 1, 'days',
 N'[{"key":"sent","label":"Send quote","next":"customer_approval"}]'),

('support_ticket', 6, 'customer_approval', N'Customer approval', N'Customer approves, questions or rejects the quote.',
 'approval', 'customer', 'party', 'customer', 7, 'days',
 N'[{"key":"approve","label":"Approve","next":"develop"},
    {"key":"query","label":"Ask about quote","next":"price_quote","requires_comment":true},
    {"key":"reject","label":"Reject","end":"cancelled","requires_comment":true}]'),

('support_ticket', 7, 'develop', N'Develop', N'Programmer does the work.',
 'task', 'employee', 'party', 'programmer', 5, 'days',
 N'[{"key":"done","label":"Ready for review","next":"code_review"}]'),

('support_ticket', 8, 'code_review', N'Code review', N'Manager reviews the work.',
 'approval', 'employee', 'party', 'manager', 1, 'days',
 N'[{"key":"pass","label":"Pass","next":"deliver"},
    {"key":"rework","label":"Rework","next":"develop","requires_comment":true}]'),

('support_ticket', 9, 'deliver', N'Deliver', N'Deliver to the customer and close.',
 'task', 'employee', 'party', 'account_exec', 1, 'days',
 N'[{"key":"delivered","label":"Delivered","end":"completed"}]');

-- progress labels: what customers and vendors see while it is not their step
-- (both sides see the same label, so a label never names the other party)
CREATE TABLE #label (template_key varchar(50), step_key varchar(50), label nvarchar(100));
INSERT INTO #label VALUES
 ('spo',            'review_request',    N'Request under review'),
 ('spo',            'vendor_quote',      N'Quote in preparation'),
 ('spo',            'price_quote',       N'Quote in preparation'),
 ('spo',            'customer_review',   N'Awaiting confirmation'),
 ('spo',            'handle_query',      N'Question being answered'),
 ('spo',            'place_po',          N'Order being placed'),
 ('spo',            'vendor_fulfil',     N'In production'),
 ('spo',            'receive_item',      N'Quality check'),
 ('spo',            'ship_customer',     N'Preparing shipment'),
 ('support_ticket', 'triage',            N'Under review'),
 ('support_ticket', 'customer_info',     N'Waiting for information'),
 ('support_ticket', 'manager_review',    N'Under review'),
 ('support_ticket', 'estimate',          N'Estimate in preparation'),
 ('support_ticket', 'price_quote',       N'Quote in preparation'),
 ('support_ticket', 'customer_approval', N'Awaiting approval'),
 ('support_ticket', 'develop',           N'In progress'),
 ('support_ticket', 'code_review',       N'In review'),
 ('support_ticket', 'deliver',           N'Ready for delivery');

-- only steps for templates inserted in this run
DELETE s FROM #step s WHERE NOT EXISTS (SELECT 1 FROM #tpl t WHERE t.template_key = s.template_key);

WHILE EXISTS (SELECT 1 FROM #step WHERE id IS NULL)
BEGIN
    EXEC #new_ulid @id OUTPUT;
    UPDATE TOP (1) #step SET id = @id WHERE id IS NULL;
END;

INSERT INTO wf.wf_step_def
       (id, tenant_id, business_unit_id, template_id, step_key, name, description, progress_label,
        step_type, step_order, performer_role, assignee_source, assignee_key, handler_key, outcomes,
        due_after, due_unit, created_at, updated_at, created_by, updated_by)
SELECT s.id, @tenant_id, @root_bu_id, t.id, s.step_key, s.name, s.description, l.label,
       s.step_type, s.step_order, s.performer_role, s.assignee_source, s.assignee_key, NULL, s.outcomes,
       s.due_after, s.due_unit, @now, @now, @admin_user_id, @admin_user_id
  FROM #step s
  JOIN #tpl  t ON t.template_key = s.template_key
  LEFT JOIN #label l ON l.template_key = s.template_key AND l.step_key = s.step_key;

COMMIT TRANSACTION;

SELECT (SELECT COUNT(*) FROM #tpl)  AS templates_inserted,
       (SELECT COUNT(*) FROM #step) AS steps_inserted;
GO


/* =====================================================================
   5. VERIFY — publish rules. Every query except 6a should return 0 rows.
   ===================================================================== */

-- 6a. Overview (expect 2 templates x 9 steps at ROOT)
SELECT t.template_key, t.version_no, t.status, t.trigger_type, t.reference_prefix, t.start_step_key,
       COUNT(d.id) AS steps
  FROM wf.wf_template t
  LEFT JOIN wf.wf_step_def d ON d.template_id = t.id AND d.is_deleted = 0
 WHERE t.is_deleted = 0
 GROUP BY t.template_key, t.version_no, t.status, t.trigger_type, t.reference_prefix, t.start_step_key;

-- 6b. start_step_key must exist
SELECT t.template_key, t.start_step_key
  FROM wf.wf_template t
 WHERE t.is_deleted = 0
   AND NOT EXISTS (SELECT 1 FROM wf.wf_step_def d
                    WHERE d.template_id = t.id AND d.step_key = t.start_step_key AND d.is_deleted = 0);

-- 6c. every "next" must be a step in the same template (or @previous)
SELECT t.template_key, d.step_key, o.[key], o.[next]
  FROM wf.wf_template t
  JOIN wf.wf_step_def d ON d.template_id = t.id AND d.is_deleted = 0
 CROSS APPLY OPENJSON(d.outcomes) WITH ([key] varchar(50) '$.key', [next] varchar(50) '$.next') o
 WHERE t.is_deleted = 0
   AND o.[next] IS NOT NULL AND o.[next] <> '@previous'
   AND NOT EXISTS (SELECT 1 FROM wf.wf_step_def x
                    WHERE x.template_id = t.id AND x.step_key = o.[next] AND x.is_deleted = 0);

-- 6d. exactly one of next / end; end value valid
SELECT d.step_key, o.[key], o.[next], o.[end]
  FROM wf.wf_step_def d
 CROSS APPLY OPENJSON(d.outcomes) WITH ([key] varchar(50) '$.key', [next] varchar(50) '$.next', [end] varchar(20) '$.end') o
 WHERE d.is_deleted = 0
   AND ((o.[next] IS NULL AND o.[end] IS NULL)
     OR (o.[next] IS NOT NULL AND o.[end] IS NOT NULL)
     OR (o.[end] IS NOT NULL AND o.[end] NOT IN ('completed','rejected','cancelled')));

-- 6e. outcome keys unique within a step
SELECT d.step_key, o.[key], COUNT(*) AS dup
  FROM wf.wf_step_def d
 CROSS APPLY OPENJSON(d.outcomes) WITH ([key] varchar(50) '$.key') o
 WHERE d.is_deleted = 0
 GROUP BY d.id, d.step_key, o.[key]
HAVING COUNT(*) > 1;

-- 6f. party roles used by steps (assignee_key) and requires_parties must be declared in party_roles
SELECT t.template_key, used.role_name, used.used_by
  FROM wf.wf_template t
 CROSS APPLY (
        SELECT d.assignee_key AS role_name, d.step_key AS used_by
          FROM wf.wf_step_def d
         WHERE d.template_id = t.id AND d.is_deleted = 0 AND d.assignee_source = 'party'
        UNION ALL
        SELECT rp.[value], d.step_key + '.' + o.[key]
          FROM wf.wf_step_def d
         CROSS APPLY OPENJSON(d.outcomes) WITH ([key] varchar(50) '$.key', rp_json nvarchar(max) '$.requires_parties' AS JSON) o
         CROSS APPLY OPENJSON(o.rp_json) rp
         WHERE d.template_id = t.id AND d.is_deleted = 0
       ) used
 WHERE t.is_deleted = 0
   AND NOT EXISTS (SELECT 1 FROM OPENJSON(t.party_roles) WITH ([role] varchar(30) '$.role') pr
                    WHERE pr.[role] = used.role_name);

-- 6g. v1 shape: task/approval only, party assignment only, a progress label, templates at ROOT
SELECT t.template_key, d.step_key, d.step_type, d.assignee_source, d.progress_label, bu.bu_type
  FROM wf.wf_step_def d
  JOIN wf.wf_template t ON t.id = d.template_id
  JOIN tenant.business_unit bu ON bu.id = t.business_unit_id
 WHERE d.is_deleted = 0 AND t.is_deleted = 0
   AND (d.step_type NOT IN ('task','approval') OR d.assignee_source <> 'party'
        OR d.progress_label IS NULL OR bu.bu_type <> 'root');

-- 6h. every step is reachable from the start step (simple reachability walk)
;WITH edges AS (
    SELECT d.template_id, d.step_key AS from_key, o.[next] AS to_key
      FROM wf.wf_step_def d
     CROSS APPLY OPENJSON(d.outcomes) WITH ([next] varchar(50) '$.next') o
     WHERE d.is_deleted = 0 AND o.[next] IS NOT NULL AND o.[next] <> '@previous'
), reach AS (
    SELECT t.id AS template_id, CAST(t.start_step_key AS varchar(50)) AS step_key,
           CAST('|' + t.start_step_key + '|' AS varchar(2000)) AS path
      FROM wf.wf_template t WHERE t.is_deleted = 0
    UNION ALL
    SELECT r.template_id, CAST(e.to_key AS varchar(50)),
           CAST(r.path + e.to_key + '|' AS varchar(2000))
      FROM reach r
      JOIN edges e ON e.template_id = r.template_id AND e.from_key = r.step_key
     WHERE r.path NOT LIKE '%|' + e.to_key + '|%'
)
SELECT t.template_key, d.step_key AS unreachable_step
  FROM wf.wf_step_def d
  JOIN wf.wf_template t ON t.id = d.template_id
 WHERE d.is_deleted = 0
   AND NOT EXISTS (SELECT 1 FROM reach r WHERE r.template_id = d.template_id AND r.step_key = d.step_key)
OPTION (MAXRECURSION 1000);
GO

IF OBJECT_ID('tempdb..#new_ulid') IS NOT NULL DROP PROCEDURE #new_ulid;
GO
