-- Tỷ lệ ngày bị loại do "hết hàng" theo mã (60 ngày). Chạy trước và sau migration 346 + usp_FVN_AI_Nightly.
SELECT SiteCode, PartNo,
       COUNT(*) AS Ngay,
       SUM(CASE WHEN IsCensored=1 THEN 1 ELSE 0 END) AS NgayBiLoai,
       CAST(100.0*SUM(CASE WHEN IsCensored=1 THEN 1 ELSE 0 END)/COUNT(*) AS decimal(5,1)) AS PhanTramBiLoai
FROM MES.FVN_AiForecast
WHERE Method='AVG28' AND ActualQty IS NOT NULL OR Method='AVG28' AND IsCensored=1
GROUP BY SiteCode, PartNo
ORDER BY PhanTramBiLoai DESC, PartNo;
