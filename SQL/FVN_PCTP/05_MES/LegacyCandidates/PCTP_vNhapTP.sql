/*
    HISTORICAL LEGACY VIEW — RETIRED; DO NOT DEPLOY.
    The old B30AccDoc / vB20Item / Stocktp implementation has been removed from this
    candidate so it cannot be accidentally installed in FVN_PCTP.

    Use ordered migration:
      SQL/FVN_PCTP/05_MES/Migrations/111_MES_RetireBravoNhapTPView.sql

    Migration 111 creates dbo.vNhapTP as a compatibility projection of
    dbo.vFVN_NhapTP (migration 094), backed by MES production lots and inventory.
    The active application should prefer dbo.vFVN_NhapTP and filter by SiteCode.
*/
