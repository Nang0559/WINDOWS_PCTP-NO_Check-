-- CHỈ ĐỌC. Liệt kê mọi module SQL còn hard-code tiền tố QR. Chạy trước/sau 351; bật tiền tố mới (usp_FVN_QrPrefix_SetEmit) chỉ khi cột Remaining = 0
-- cho các module không nằm trong danh sách "cố ý giữ" (bộ sinh QR cũ + tem ghép FVNF/FVNG sẽ gỡ cùng WP3/WP4).
SET NOCOUNT ON;
SELECT s.name+N'.'+o.name AS ModuleName, o.type_desc,
       CASE WHEN m.definition LIKE N'%FVN-HU:%' THEN 1 ELSE 0 END AS HasFvnHu,
       CASE WHEN m.definition LIKE N'%FVN1|%'   THEN 1 ELSE 0 END AS HasFvn1,
       CASE WHEN m.definition LIKE N'%FVNF|%' OR m.definition LIKE N'%FVNG|%' THEN 1 ELSE 0 END AS HasCombineTem,
       CASE WHEN m.definition LIKE N'%FVNFG|%' OR m.definition LIKE N'%ufn_FVN_QrKind%' OR m.definition LIKE N'%/* 351 */%' THEN 1 ELSE 0 END AS AlreadyRegistryAware
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNF|%' OR m.definition LIKE N'%FVNG|%'
ORDER BY ModuleName;
GO
