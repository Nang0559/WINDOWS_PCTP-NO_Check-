using OfficeOpenXml;
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Đọc file Excel kế hoạch sản xuất theo ca (hàng 1 là tiêu đề cột). Dùng chung cho form Upload kế hoạch cũ và nút
    /// "Upload Excel kế hoạch…" của màn hình layout. Site và Chuyền (ProductionLineCode) do người dùng chọn trên màn hình
    /// upload và được truyền vào <see cref="Read"/>, KHÔNG đọc từ file (cột SiteCode / ProductionLineCode nếu còn trong file bị bỏ qua).
    /// Cột bắt buộc: PlanNo, PlanDate, ShiftCode, ProductPartNo, PlannedQty, UomCode; PlanLineNo (hoặc LineNo cũ), PlannedStart, PlannedEnd tùy chọn.
    /// </summary>
    public static class ProductionPlanExcelReader
    {
        public static IList<string> GetSheetNames(string path)
        {
            using (var package = new ExcelPackage(new FileInfo(path)))
                return package.Workbook.Worksheets.Select(w => w.Name).ToList();
        }

        /// <summary>Cột Site / Chuyền của file mẫu cũ còn trong sheet (bị bỏ qua vì đã chọn trên màn hình upload).</summary>
        public static IList<string> LegacyColumnsPresent(string path, string sheetName)
        {
            using (var package = new ExcelPackage(new FileInfo(path)))
            {
                var ws = package.Workbook.Worksheets[sheetName];
                var found = new List<string>();
                if (ws == null || ws.Dimension == null) return found;
                for (int c=1;c<=ws.Dimension.End.Column;c++)
                {
                    var h=(ws.Cells[1,c].Text ?? "").Trim();
                    if (string.Equals(h,"SiteCode",StringComparison.OrdinalIgnoreCase) || string.Equals(h,"ProductionLineCode",StringComparison.OrdinalIgnoreCase))
                        found.Add(h);
                }
                return found;
            }
        }

        public static List<ProductionPlanImportRow> Read(string path, string sheetName, string siteCode, string productionLineCode)
        {
            siteCode=(siteCode ?? "").Trim(); productionLineCode=(productionLineCode ?? "").Trim();
            if (siteCode.Length==0) throw new InvalidOperationException("Chưa chọn Site.");
            if (productionLineCode.Length==0) throw new InvalidOperationException("Chưa chọn chuyền sản xuất.");
            using (var package = new ExcelPackage(new FileInfo(path)))
            {
                var ws = package.Workbook.Worksheets[sheetName];
                if (ws == null || ws.Dimension == null) throw new InvalidOperationException("Sheet không có dữ liệu.");
                var headers = new Dictionary<string,int>(StringComparer.OrdinalIgnoreCase);
                for (int c=1;c<=ws.Dimension.End.Column;c++)
                {
                    var h=(ws.Cells[1,c].Text ?? "").Trim();
                    if (h.Length>0) headers[h]=c;
                }
                string[] required={"PlanNo","PlanDate","ShiftCode","ProductPartNo","PlannedQty","UomCode"};
                foreach(var h in required) if(!headers.ContainsKey(h)) throw new InvalidOperationException("Thiếu cột bắt buộc: "+h);
                // Số thứ tự dòng trong kế hoạch: cột PlanLineNo (hoặc LineNo của file cũ) là tùy chọn. "LineNo" KHÔNG phải mã chuyền
                // (chuyền chọn trên màn hình upload). Không có cột thì hệ thống đánh số 1, 2, 3... trong từng PlanNo theo thứ tự dòng.
                string lineNoKey=headers.ContainsKey("PlanLineNo")?"PlanLineNo":(headers.ContainsKey("LineNo")?"LineNo":null);
                var autoLineNo=new Dictionary<string,int>(StringComparer.OrdinalIgnoreCase);
                // Số dòng người dùng điền sẵn trong từng PlanNo: dòng để trống được đánh số bù, tránh trùng với số đã điền.
                var explicitLineNo=new Dictionary<string,HashSet<int>>(StringComparer.OrdinalIgnoreCase);
                Func<int,string,string> cell=(row,key)=>headers.ContainsKey(key)?(ws.Cells[row,headers[key]].Text ?? "").Trim():null;
                Func<int,bool> rowIsEmpty=row=>Enumerable.Range(1,ws.Dimension.End.Column).All(c=>string.IsNullOrWhiteSpace(ws.Cells[row,c].Text));
                if(lineNoKey!=null)
                {
                    for(int r=2;r<=ws.Dimension.End.Row;r++)
                    {
                        if(rowIsEmpty(r)) continue;
                        string text=cell(r,lineNoKey);
                        if(string.IsNullOrEmpty(text)) continue;
                        int n; if(!TryParseInt(text,out n)) throw new InvalidOperationException(lineNoKey+" không hợp lệ tại dòng "+r+" (cần số nguyên dương hoặc để trống).");
                        if(n<=0) throw new InvalidOperationException(lineNoKey+" phải lớn hơn 0 tại dòng "+r+".");
                        string key=(cell(r,"PlanNo") ?? string.Empty);
                        HashSet<int> set; if(!explicitLineNo.TryGetValue(key,out set)) explicitLineNo[key]=set=new HashSet<int>();
                        if(!set.Add(n)) throw new InvalidOperationException(lineNoKey+" "+n+" bị trùng trong kế hoạch "+key+" tại dòng "+r+".");
                    }
                }
                var result=new List<ProductionPlanImportRow>();
                for(int r=2;r<=ws.Dimension.End.Row;r++)
                {
                    if(rowIsEmpty(r)) continue;
                    foreach(var h in required)
                        if(string.IsNullOrEmpty(cell(r,h))) throw new InvalidOperationException(h+" để trống tại dòng "+r+".");
                    DateTime planDate;
                    if(!TryCellDate(ws.Cells[r,headers["PlanDate"]],out planDate))
                        throw new InvalidOperationException("PlanDate không hợp lệ tại dòng "+r+".");
                    int lineNo;
                    string lineNoText=lineNoKey==null?null:cell(r,lineNoKey);
                    if(string.IsNullOrEmpty(lineNoText))
                    {
                        // Không có cột, hoặc có cột nhưng ô để trống (template tải về để trống cột này) => tự đánh số 1, 2, 3... trong từng PlanNo.
                        string planKey=(cell(r,"PlanNo") ?? string.Empty);
                        HashSet<int> used; explicitLineNo.TryGetValue(planKey,out used);
                        int last; autoLineNo.TryGetValue(planKey,out last);
                        do { last++; } while(used!=null && used.Contains(last));
                        lineNo=last; autoLineNo[planKey]=last;
                    }
                    else if(!TryParseInt(lineNoText,out lineNo)) throw new InvalidOperationException(lineNoKey+" không hợp lệ tại dòng "+r+".");
                    decimal qty; if(!decimal.TryParse(cell(r,"PlannedQty"),NumberStyles.Number,CultureInfo.InvariantCulture,out qty)
                       && !decimal.TryParse(cell(r,"PlannedQty"),out qty)) throw new InvalidOperationException("PlannedQty không hợp lệ tại dòng "+r+".");
                    if(qty<=0) throw new InvalidOperationException("PlannedQty phải lớn hơn 0 tại dòng "+r+".");
                    DateTime? startValue=null,endValue=null;
                    if(headers.ContainsKey("PlannedStart") && !string.IsNullOrEmpty(cell(r,"PlannedStart")))
                    { DateTime d; if(!TryCellDate(ws.Cells[r,headers["PlannedStart"]],out d)) throw new InvalidOperationException("PlannedStart không hợp lệ tại dòng "+r+"."); startValue=d; }
                    if(headers.ContainsKey("PlannedEnd") && !string.IsNullOrEmpty(cell(r,"PlannedEnd")))
                    { DateTime d; if(!TryCellDate(ws.Cells[r,headers["PlannedEnd"]],out d)) throw new InvalidOperationException("PlannedEnd không hợp lệ tại dòng "+r+"."); endValue=d; }
                    string partSource=string.IsNullOrWhiteSpace(cell(r,"ProductPartSource"))?"IFS":cell(r,"ProductPartSource").ToUpperInvariant();
                    if(partSource!="IFS" && partSource!="MANUAL") throw new InvalidOperationException("ProductPartSource chỉ nhận IFS hoặc MANUAL tại dòng "+r+".");
                    result.Add(new ProductionPlanImportRow {
                        SiteCode=siteCode,PlanNo=cell(r,"PlanNo"),PlanDate=planDate,LineNo=lineNo,
                        ShiftCode=cell(r,"ShiftCode"),ProductionLineCode=productionLineCode,
                        ProductPartNo=cell(r,"ProductPartNo"),ProductPartSource=partSource,PlannedQty=qty,UomCode=cell(r,"UomCode"),
                        PlannedStart=startValue,PlannedEnd=endValue
                    });
                }
                return result;
            }
        }

        private static readonly string[] DateFormats={"yyyy-MM-dd","yyyy-MM-dd HH:mm","yyyy-MM-dd HH:mm:ss","dd/MM/yyyy","d/M/yyyy","dd/MM/yyyy HH:mm","d/M/yyyy H:mm"};

        /// <summary>Số nguyên; chấp nhận ô số Excel hiển thị "1" hoặc "1.0".</summary>
        private static bool TryParseInt(string text,out int value)
        {
            if(int.TryParse(text,NumberStyles.Integer,CultureInfo.InvariantCulture,out value)) return true;
            decimal d;
            if(decimal.TryParse(text,NumberStyles.Number,CultureInfo.InvariantCulture,out d) && d==Math.Truncate(d) && d>=int.MinValue && d<=int.MaxValue)
            { value=(int)d; return true; }
            value=0; return false;
        }

        /// <summary>Đọc ngày từ giá trị thật của ô (DateTime / số serial Excel) trước; không phụ thuộc định dạng hiển thị (vd. mm-dd-yy) hay culture máy.</summary>
        private static bool TryCellDate(ExcelRange c,out DateTime value)
        {
            object v=c.Value;
            if(v is DateTime){ value=(DateTime)v; return true; }
            if(v is double){ try{ value=DateTime.FromOADate((double)v); return true; }catch(ArgumentException){} }
            string text=(c.Text ?? string.Empty).Trim();
            if(DateTime.TryParseExact(text,DateFormats,CultureInfo.InvariantCulture,DateTimeStyles.None,out value)) return true;
            if(DateTime.TryParse(text,CultureInfo.InvariantCulture,DateTimeStyles.AssumeLocal,out value)) return true;
            return DateTime.TryParse(text,out value);
        }
    }
}
