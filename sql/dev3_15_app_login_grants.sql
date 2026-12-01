/*
    dev3_15_app_login_grants.sql
    Database: deevo_app_dev3
    Requires: database user deevo_app (the application's restricted login), dev3_11 (rpt procedures)

    In dev3, deevo_app has SELECT / INSERT / UPDATE / DELETE on the framework schemas but no
    EXECUTE at all, so every report and lookup procedure fails with error 229 ("The EXECUTE
    permission was denied") when the app connects as deevo_app. Local .env connects as the
    owner login, which hides it.

    dev2 granted EXECUTE on the whole database and on schema rpt. This grants only what the
    framework calls: the rpt procedures. Product schemas that add procedures grant their own.

    The audit log stays append-only (UPDATE / DELETE denied); this script does not touch it.

    Apply as the DDL/owner login. Safe to rerun.
*/
USE [deevo_app_dev3];
GO

IF DATABASE_PRINCIPAL_ID('deevo_app') IS NULL
    THROW 51070, N'Database user deevo_app does not exist.', 1;

GRANT EXECUTE ON SCHEMA::rpt TO deevo_app;
GO
