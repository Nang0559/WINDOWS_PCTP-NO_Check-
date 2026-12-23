/* READ-ONLY QA verifier. No DDL/DML, no dynamic execution, no DB selection. */
SET NOCOUNT ON;

DECLARE @Expected TABLE
(
    ProcedureName sysname NOT NULL,
    ParameterName sysname NOT NULL,
    ExpectedCharacters int NOT NULL
);

INSERT @Expected (ProcedureName, ParameterName, ExpectedCharacters)
VALUES
 (N'MES.usp_FVN_ComponentIssue_ResolveHandlingUnit', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_HandlingUnit_GetMaterialBalance', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_HandlingUnit_WipOpeningBalance', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_WhVoucher_ResolveReturnCarton', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_WhVoucher_PostCarton', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_ComponentNgReturn_ReceiveWip', N'@HandlingUnitQrPayload', 850),
 (N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit', N'@HandlingUnitQrPayload', 850);

SELECT e.ProcedureName,
       e.ParameterName,
       e.ExpectedCharacters,
       p.max_length / 2 AS ActualCharacters,
       CASE
           WHEN o.object_id IS NULL THEN N'MISSING_PROCEDURE'
           WHEN p.parameter_id IS NULL THEN N'MISSING_PARAMETER'
           WHEN TYPE_NAME(p.user_type_id) <> N'nvarchar' THEN N'WRONG_TYPE'
           WHEN p.max_length / 2 <> e.ExpectedCharacters THEN N'WIDTH_MISMATCH'
           ELSE N'PASS'
       END AS CheckResult
FROM @Expected e
LEFT JOIN sys.objects o ON o.object_id = OBJECT_ID(e.ProcedureName, N'P')
LEFT JOIN sys.parameters p ON p.object_id = o.object_id AND p.name = e.ParameterName
ORDER BY e.ProcedureName;
