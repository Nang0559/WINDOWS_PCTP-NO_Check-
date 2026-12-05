/*
 Diagnostic 177 (read-only): why does the delivery QR scan refuse a customer label?
 Screen text: "Mã khách trên tem [28130KWW7403] không khớp dòng đơn nào có mã FCC [28130-KWW-7403-HTVG]."

 The scan accepts the customer-label code only when ONE of these holds (DeliverySessionLineResolver + migration 176):
   1. it equals the order line CustomerPartNo ignoring '-', spaces and case;
   2. it equals the factory (FCC) part of the line;
   3. MES.fn_FVN_DeliveryPartCheck returns MATCH: IFS Cross Reference of THIS customer (CustomerNo of the session) maps the
      label code -> a Sales Part -> exactly one Inventory Part equal to the line FCC part, with 1:1 unit conversion.
 Run in FVN_PCTP. Fill the four variables, run all result sets. No data is changed.
*/
SET NOCOUNT ON;
DECLARE @SiteCode    nvarchar(30)  = N'';                        -- Site of the delivery session
DECLARE @CustomerNo  nvarchar(30)  = N'';                        -- IFS CUSTOMER_NO of the session (the HVN customer id in IFS, not the PC-TP short name)
DECLARE @LabelPart   nvarchar(100) = N'28130KWW7403';            -- customer code read from the label
DECLARE @FactoryPart nvarchar(100) = N'28130-KWW-7403-HTVG';     -- FCC part of the order line

DECLARE @Key nvarchar(100) = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@LabelPart)), N'-', N''), N' ', N''));

SELECT N'1 customers known to IFS with a name like the one you typed' AS Section, c.CustomerNo
FROM IFS.FVN_Customer AS c
WHERE @CustomerNo <> N'' AND c.CustomerNo LIKE N'%' + @CustomerNo + N'%';

SELECT N'2 cross references with the same / prefix / suffix code (ALL customers)' AS Section,
       e.SiteCode, e.CustomerNo, e.CustomerPartNo, e.CustomerPartKey, e.CatalogNo, e.InventoryPartNo, e.SourceCode, e.IsEffective
FROM MES.vw_FVN_SalesPartCrossReferenceEffective AS e
WHERE (@SiteCode = N'' OR e.SiteCode = @SiteCode)
  AND LEN(e.CustomerPartKey) >= 6
  AND (e.CustomerPartKey = @Key OR e.CustomerPartKey LIKE @Key + N'%' OR @Key LIKE e.CustomerPartKey + N'%')
ORDER BY CASE WHEN e.CustomerPartKey = @Key THEN 0 ELSE 1 END, e.CustomerNo, e.CustomerPartNo;

SELECT N'3 sales part(s) of the FCC part' AS Section,
       e.SiteCode, e.CatalogNo, e.InventoryPartNo, e.IfsInventoryPartNo, e.IfsActivePart, e.IfsSalesPartStatus, e.SourceCode, e.IsEffective
FROM MES.vw_FVN_SalesPartEffective AS e
WHERE (@SiteCode = N'' OR e.SiteCode = @SiteCode)
  AND (e.InventoryPartNo = @FactoryPart OR e.IfsInventoryPartNo = @FactoryPart OR e.CatalogNo = @FactoryPart);

IF @SiteCode <> N'' AND @CustomerNo <> N''
BEGIN
    SELECT N'4 factory parts the label code resolves to for this customer' AS Section, k.*
    FROM MES.fn_FVN_StockPartCandidates(@SiteCode, @CustomerNo, @LabelPart) AS k;

    SELECT N'5 delivery check (MATCH = the scan accepts it)' AS Section, k.*
    FROM MES.fn_FVN_DeliveryPartCheck(@SiteCode, @CustomerNo, @LabelPart, @FactoryPart) AS k;
END
ELSE
    SELECT N'4/5 skipped: fill @SiteCode and @CustomerNo' AS Section;

/* Reading the result:
   - set 2 empty                      -> IFS has no cross reference for the label code at all. Add it in IFS, or ALLOW it in
                                         the new screen (Mã khách tab) for this customer and the Sales Part of set 3.
   - set 2 shows only the -HTVG code   -> IFS keeps the customer code WITH the suffix; the label prints it WITHOUT.
                                         ALLOW the label code for the same Sales Part (alias), keep the IFS row.
   - set 2 shows the code under another CustomerNo -> the session customer id differs from IFS CUSTOMER_NO; fix the customer map.
   - set 5 = MATCH_CONVERSION          -> unit conversion is not 1:1; the scan refuses by design (fix the factor in IFS).
   - set 5 = MISMATCH                  -> the code maps to another factory part / several Sales Parts; read set 4. */
