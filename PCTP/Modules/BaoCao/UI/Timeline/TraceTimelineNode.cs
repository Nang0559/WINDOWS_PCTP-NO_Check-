using PCTP.Modules.BaoCao.Application.Contracts.Queries;
using PCTP.Modules.BaoCao.Infrastructure.Repositories;
using System;
using System.Collections.Generic;

namespace PCTP.Modules.BaoCao.UI
{
    public enum TraceNodeKind
    {
        Delivery,
        DeliveryLot,
        Production,
        StockIn,
        StockOut,
        StockOther,
        Missing,
        Invalid,
        /// <summary>LOT linh kiện đã tiêu hao cho LOT thành phẩm, theo cây BOM (genealogy).</summary>
        Component,
        /// <summary>Node đầu nhóm cây BOM của một LOT thành phẩm: bấm để mở / thu gọn các node linh kiện của nhóm.</summary>
        BomGroup
    }

    /// <summary>Một trường trong chi tiết node (dùng để vẽ chi tiết node vào PDF / bản in).</summary>
    public sealed class TraceDetailField
    {
        public string Label;
        public string Value;
        /// <summary>True: giá trị dài (nguồn, khóa, ghi chú...) - chiếm cả bề ngang thẻ thay vì nửa thẻ.</summary>
        public bool Wide;
    }

    /// <summary>Một node trên timeline truy vết (giao hàng / phân bổ LOT / sản xuất / lịch sử kho / cảnh báo thiếu).</summary>
    public sealed class TraceTimelineNode
    {
        public TraceNodeKind Kind;
        public string Title;
        public string EventType;
        public DateTime? EventTime;
        public string LotNo;
        public string PartNo;
        public decimal? Quantity;
        public string FromLocation;
        public string ToLocation;
        public string QrCode;
        public string CustomerLabel;
        public string CustomerName;
        public string DocumentNo;
        public string UserName;
        public string SourceName;
        public string SourceKey;
        public string EvidenceStatus;
        public string Subtitle;
        public string Note;
        /// <summary>Khóa sắp xếp. Cảnh báo thiếu SX đứng đầu, thiếu lịch sử kho đứng cuối.</summary>
        public DateTime SortTime;
        public int SortOrder;
        /// <summary>LOT thành phẩm sở hữu node (node linh kiện): giữ các linh kiện đi liền nhau theo từng LOT thành phẩm khi sắp xếp.</summary>
        public string GroupLot;
        /// <summary>Thứ tự duyệt cây BOM (cha trước con) của node linh kiện; 0 = không thuộc cây BOM.</summary>
        public int BomSeq;
        /// <summary>Cấp BOM của node linh kiện (1 = linh kiện của thành phẩm, 2 = của bán thành phẩm...).</summary>
        public int BomLevel;
        /// <summary>True: node đầu nhóm cây BOM (khóa nhóm = GroupLot). Bấm vào để mở / thu gọn.</summary>
        public bool IsGroupHeader;
        /// <summary>True: node chi tiết của cây BOM, bị ẩn khi nhóm (GroupLot) đang thu gọn.</summary>
        public bool Collapsible;

        /// <summary>" | BTP ảo X (CĐ Y)" khi dòng vật tư được bung từ BTP VIRTUAL; rỗng nếu không.</summary>
        public static string VirtualSuffix(string virtualParentPartNo, string virtualOperationNo)
        {
            if (string.IsNullOrWhiteSpace(virtualParentPartNo)) return string.Empty;
            return " | BTP ảo " + virtualParentPartNo.Trim() +
                (string.IsNullOrWhiteSpace(virtualOperationNo) ? string.Empty : " (CĐ " + virtualOperationNo.Trim() + ")");
        }

        public static string ValueOrDash(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? "-" : value.Trim();
        }

        private static string Qty(decimal? q)
        {
            return q.HasValue ? q.Value.ToString("N0") : "-";
        }

        /// <summary>Giờ giao: NGAYGIAO (ngày) + GIOGIAO nếu parse được.</summary>
        public static DateTime? DeliveryMoment(DeliveryTraceRow row)
        {
            if (row == null || !row.DeliveryDate.HasValue) return null;
            TimeSpan t;
            if (!string.IsNullOrWhiteSpace(row.DeliveryTime) && TimeSpan.TryParse(row.DeliveryTime.Trim(), out t) &&
                t >= TimeSpan.Zero && t < TimeSpan.FromDays(1))
                return row.DeliveryDate.Value.Date + t;
            return row.DeliveryDate.Value.Date;
        }

        public string DetailText()
        {
            string nl = Environment.NewLine;
            return
                "Trạng thái bằng chứng : " + EvidenceStatus + nl +
                "Loại sự kiện          : " + EventType + nl +
                "Thời gian             : " + (EventTime.HasValue ? EventTime.Value.ToString("dd/MM/yyyy HH:mm:ss") : "Không có dữ liệu") + nl +
                "LOT                   : " + ValueOrDash(LotNo) + nl +
                "Mã hàng               : " + ValueOrDash(PartNo) + nl +
                "Số lượng              : " + Qty(Quantity) + nl +
                "Vị trí từ             : " + ValueOrDash(FromLocation) + nl +
                "Vị trí đến            : " + ValueOrDash(ToLocation) + nl +
                "QR                    : " + ValueOrDash(QrCode) + nl +
                "Tem khách hàng        : " + ValueOrDash(CustomerLabel) + nl +
                "Khách hàng            : " + ValueOrDash(CustomerName) + nl +
                "Chứng từ              : " + ValueOrDash(DocumentNo) + nl +
                "Người thực hiện       : " + ValueOrDash(UserName) + nl +
                "Nguồn dữ liệu         : " + ValueOrDash(SourceName) + nl +
                "Khóa tra cứu/đối chiếu: " + ValueOrDash(SourceKey) + nl +
                nl + Note;
        }

        /// <summary>
        /// Chi tiết node dạng danh sách trường, cùng nội dung với <see cref="DetailText"/> (panel chi tiết trên màn hình) cộng Mô tả.
        /// Dùng cho PDF / bản in. Trường tùy chọn không có dữ liệu bị bỏ qua cho gọn thẻ; sáu trường đầu luôn hiện.
        /// </summary>
        public List<TraceDetailField> DetailFields()
        {
            var list = new List<TraceDetailField>();
            Action<string, string, bool, bool> add = (label, value, wide, always) =>
            {
                string v = string.IsNullOrWhiteSpace(value) ? null : value.Trim();
                if (v == null && !always) return;
                list.Add(new TraceDetailField { Label = label, Value = v ?? "-", Wide = wide });
            };

            add("Trạng thái", EvidenceStatus, false, true);
            add("Loại sự kiện", EventType, false, true);
            add("Thời gian", EventTime.HasValue ? EventTime.Value.ToString("dd/MM/yyyy HH:mm:ss") : "Không có dữ liệu", false, true);
            add("LOT", LotNo, false, true);
            add("Mã hàng", PartNo, false, true);
            add("Số lượng", Quantity.HasValue ? Qty(Quantity) : null, false, true);
            add("Vị trí từ", FromLocation, false, false);
            add("Vị trí đến", ToLocation, false, false);
            add("QR", QrCode, false, false);
            add("Tem khách hàng", CustomerLabel, false, false);
            add("Khách hàng", CustomerName, false, false);
            add("Chứng từ", DocumentNo, false, false);
            add("Người thực hiện", UserName, false, false);
            add("Nguồn dữ liệu", SourceName, true, false);
            add("Khóa đối chiếu", SourceKey, true, false);
            add("Mô tả", Subtitle, true, false);
            add("Ghi chú", Note, true, false);
            return list;
        }

        public static TraceTimelineNode ForDelivery(DeliveryTraceRow row, int lotCount)
        {
            DateTime? when = DeliveryMoment(row);
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Delivery,
                Title = "Giao hàng",
                EventType = "DELIVERY",
                EventTime = when,
                LotNo = row.LotNoRaw,
                PartNo = row.PartNo,
                Quantity = row.Quantity,
                QrCode = row.QRCode,
                CustomerLabel = row.CustomerLabelData,
                CustomerName = row.CustomerName,
                DocumentNo = row.DocumentNo,
                SourceName = "dbo.LUUPHIEUGIAOHANG + dbo.LUUDOCQRCODE",
                SourceKey = row.DeliveryKey,
                EvidenceStatus = "Có phiếu giao; LOT ghép gồm " + lotCount + " LOT",
                Subtitle = "Phiếu: " + ValueOrDash(row.DocumentNo) + " | KH: " + ValueOrDash(row.CustomerName) +
                    " | " + lotCount + " LOT | SL giao: " + Qty(row.Quantity),
                Note = "LOT trên phiếu giao (LUUPHIEUGIAOHANG.LOT) là LOT ghép dạng LOT1-SL1,LOT2-SL2. Mỗi LOT được tách riêng và tra cứu sản xuất / lịch sử kho độc lập. QR/tem lấy từ LUUDOCQRCODE qua nhà máy, mã hàng, ngày và giờ giao (không phải khóa ngoại duy nhất nên cần đối soát khi trùng điều kiện).",
                SortTime = when ?? DateTime.MaxValue,
                SortOrder = 30
            };
        }

        public static TraceTimelineNode ForDeliveryLot(DeliveryTraceRow row, DeliveryLotTraceRow lot, int index, int total)
        {
            DateTime? when = DeliveryMoment(row);
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.DeliveryLot,
                Title = "Phân bổ LOT " + index + "/" + total,
                EventType = "DELIVERY_LOT",
                EventTime = when,
                LotNo = lot.LotNo,
                PartNo = row.PartNo,
                Quantity = lot.Quantity > 0 ? (decimal?)lot.Quantity : null,
                QrCode = lot.QRCode,
                CustomerLabel = row.CustomerLabelData,
                CustomerName = row.CustomerName,
                DocumentNo = row.DocumentNo,
                SourceName = "LOT ghép trong LUUPHIEUGIAOHANG.LOT",
                SourceKey = row.DeliveryKey + " / " + lot.LotNo,
                EvidenceStatus = "Có bằng chứng phân bổ LOT",
                Subtitle = "SL giao từ LOT này: " + (lot.Quantity > 0 ? lot.Quantity.ToString("N0") : "-") + " | LOT " + index + "/" + total,
                Note = "LOT và số lượng được tách từ trường LOT ghép của phiếu giao. Khóa tra cứu: 20 ký tự đầu của LOT.",
                SortTime = (when ?? DateTime.MaxValue),
                SortOrder = 31
            };
        }

        public static TraceTimelineNode InvalidLot(DeliveryTraceRow row, string rawToken, string error)
        {
            DateTime? when = DeliveryMoment(row);
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Invalid,
                Title = "LOT không hợp lệ",
                EventType = "INVALID_DELIVERY_LOT",
                EventTime = when,
                LotNo = rawToken,
                PartNo = row.PartNo,
                CustomerName = row.CustomerName,
                DocumentNo = row.DocumentNo,
                SourceName = "dbo.LUUPHIEUGIAOHANG.LOT",
                SourceKey = row.DeliveryKey,
                EvidenceStatus = "Không nhận diện được LOT",
                Subtitle = error,
                Note = "Token này không được dùng để tra cứu. Các LOT hợp lệ khác trong LOT ghép vẫn được truy vết bình thường.",
                SortTime = (when ?? DateTime.MaxValue),
                SortOrder = 29
            };
        }

        public static TraceTimelineNode ForProduction(string lotNo, string partNo, ProductionLotTraceRow prod,
            string qr, string customer, string document)
        {
            DateTime? when = prod.ProductionDate;
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Production,
                Title = "Sản xuất",
                EventType = "PRODUCTION",
                EventTime = when,
                LotNo = prod.Lot,
                PartNo = prod.PartNo,
                Quantity = prod.ProducedQty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = document,
                SourceName = "dbo.STOCKTP (cột sản xuất)",
                SourceKey = "LOT=" + prod.Lot,
                EvidenceStatus = "Có bản ghi sản xuất cho LOT",
                Subtitle = "Ca: " + (prod.Shift.HasValue ? prod.Shift.Value.ToString() : "-") +
                    " | Line: " + ValueOrDash(prod.LineCode) +
                    " | SL SX: " + Qty(prod.ProducedQty) +
                    " | Nhập TP: " + (prod.ReceivedDate.HasValue ? prod.ReceivedDate.Value.ToString("dd/MM/yyyy") : "-") + " (" + Qty(prod.ReceivedQty) + ")",
                Note = "Dữ kiện sản xuất lấy từ STOCKTP theo khóa LOT (13/20 ký tự). Chỉ dùng ngày/ca/SL sản xuất, ngày/SL nhập TP, line và bộ phận; không dùng tồn hiện tại làm bằng chứng lịch sử. Model: " +
                    ValueOrDash(prod.Model) + " | Bộ phận: " + ValueOrDash(prod.DeptCode),
                SortTime = when ?? DateTime.MinValue,
                SortOrder = 5
            };
        }

        // ------------------------------------------------------------------ BOM / linh kiện

        /// <summary>Node một LOT linh kiện trong cây BOM. LotNo = LOT linh kiện (hiện trên thẻ), GroupLot = LOT thành phẩm đang truy vết.</summary>
        public static TraceTimelineNode ForComponent(string finishedLotNo, string finishedPartNo, string siteCode,
            ComponentBomTraceRow c, DateTime sortTime, string qr, string customer, string document)
        {
            string indent = c.LevelNo > 1 ? new string(' ', (c.LevelNo - 1) * 2) + "└ " : string.Empty;
            string name = string.IsNullOrWhiteSpace(c.ComponentName) ? string.Empty : " - " + c.ComponentName;
            string supplier = string.IsNullOrWhiteSpace(c.SupplierName) ? ValueOrDash(c.SupplierCode) : c.SupplierName + " (" + ValueOrDash(c.SupplierCode) + ")";
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Component,
                Title = indent + "BOM C" + c.LevelNo + ": " + ValueOrDash(c.ComponentPartNo),
                EventType = "BOM_COMPONENT",
                EventTime = c.ConsumedAt,
                LotNo = c.ComponentLotNo,
                PartNo = c.ComponentPartNo,
                Quantity = c.ConsumedQty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = string.IsNullOrWhiteSpace(c.OrderNo) ? document : c.OrderNo,
                UserName = c.OperatorCode,
                SourceName = "MES.FVN_FinishedLotGenealogy + FVN_MaterialLot + FVN_ProductionOrderMaterial",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT TP=" + finishedLotNo + " | LOT LK=" + c.ComponentLotNo,
                EvidenceStatus = "Có bản ghi tiêu hao linh kiện (BOM cấp " + c.LevelNo + ")",
                Subtitle = "LOT cha: " + ValueOrDash(c.ParentLotNo) + " (" + ValueOrDash(c.ParentPartNo) + ")" +
                    " | Thao tác " + ValueOrDash(c.OperationNo) + VirtualSuffix(c.VirtualParentPartNo, c.VirtualOperationNo) +
                    " | SL dùng: " + Qty(c.ConsumedQty) + " " + c.UomCode +
                    " | LOT NCC: " + ValueOrDash(c.SupplierLotNo),
                Note = "Linh kiện" + name + Environment.NewLine +
                    "Cấp BOM: " + c.LevelNo + " (1 = linh kiện của thành phẩm, 2+ = linh kiện của bán thành phẩm)" + Environment.NewLine +
                    "LOT thành phẩm truy vết: " + ValueOrDash(finishedLotNo) + " / " + ValueOrDash(finishedPartNo) + Environment.NewLine +
                    "LOT cha trực tiếp: " + ValueOrDash(c.ParentLotNo) + " / " + ValueOrDash(c.ParentPartNo) + Environment.NewLine +
                    "Loại LOT: " + ValueOrDash(c.LotType) + Environment.NewLine +
                    "Nhà cung cấp: " + supplier + " | LOT NCC: " + ValueOrDash(c.SupplierLotNo) + Environment.NewLine +
                    "Lệnh SX: " + ValueOrDash(c.OrderNo) + " | Thao tác BOM: " + ValueOrDash(c.OperationNo) +
                    " | SL yêu cầu cả lệnh: " + Qty(c.RequiredQty) + Environment.NewLine +
                    (string.IsNullOrWhiteSpace(c.VirtualParentPartNo) ? string.Empty
                        : "Tiêu hao tại công đoạn ảo của BTP " + c.VirtualParentPartNo.Trim() + " (BTP ảo không có LOT / tồn WIP)" + Environment.NewLine) +
                    "Vị trí trên timeline theo thời điểm ghi nhận tiêu hao; tiêu hao cùng ngày sản xuất xếp trước node Sản xuất và giữ thứ tự cây BOM (cha trước con).",
                // SortTime do builder tính (TraceTimelineOrdering.ComponentSortTime). SortOrder 4 < Sản xuất (5): linh kiện
                // tiêu hao cùng mốc với sản xuất vẫn đứng TRƯỚC thành phẩm.
                SortTime = sortTime,
                SortOrder = 4,
                GroupLot = finishedLotNo,
                BomSeq = c.BomSeq,
                BomLevel = c.LevelNo,
                Collapsible = true
            };
        }

        /// <summary>Dòng BOM của lệnh chưa có LOT linh kiện nào được ghi nhận cho LOT thành phẩm.</summary>
        public static TraceTimelineNode MissingComponentLine(string finishedLotNo, string siteCode, ComponentBomGapRow gap, DateTime sortTime, int bomSeq)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "BOM thiếu LOT: " + ValueOrDash(gap.ComponentPartNo) +
                    (string.IsNullOrWhiteSpace(gap.VirtualParentPartNo) ? string.Empty : " [BTP ảo " + gap.VirtualParentPartNo.Trim() + "]"),
                EventType = "MISSING_BOM_COMPONENT",
                LotNo = null,
                PartNo = gap.ComponentPartNo,
                Quantity = gap.RequiredQty,
                DocumentNo = gap.OrderNo,
                SourceName = "MES.FVN_ProductionOrderMaterial",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT TP=" + finishedLotNo + " | Lệnh=" + ValueOrDash(gap.OrderNo) +
                    (string.IsNullOrWhiteSpace(gap.VirtualParentPartNo) ? string.Empty : " | BTP ảo=" + gap.VirtualParentPartNo.Trim()),
                EvidenceStatus = "Dòng BOM chưa có LOT linh kiện được ghi nhận",
                Subtitle = "Lệnh " + ValueOrDash(gap.OrderNo) + " | Thao tác " + ValueOrDash(gap.OperationNo) +
                    VirtualSuffix(gap.VirtualParentPartNo, gap.VirtualOperationNo) +
                    " | SL yêu cầu cả lệnh: " + Qty(gap.RequiredQty) + " " + gap.UomCode,
                Note = "Đây là cảnh báo thiếu bằng chứng: dòng BOM của lệnh sản xuất chưa có tiêu hao nào gắn với LOT thành phẩm" +
                    (string.IsNullOrWhiteSpace(gap.ComponentName) ? "." : " (" + gap.ComponentName + ").") + " Không phải một sự kiện tiêu hao.",
                SortTime = sortTime,
                SortOrder = 7,
                GroupLot = finishedLotNo,
                BomSeq = bomSeq,
                Collapsible = true
            };
        }

        /// <summary>Không dựng được cây BOM của LOT (không quyền, LOT chưa gắn MES, chưa có tiêu hao hoặc lỗi truy vấn).</summary>
        public static TraceTimelineNode MissingBom(string finishedLotNo, string partNo, string siteCode, string status, string reason, DateTime sortTime)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "Thiếu dữ liệu linh kiện (BOM)",
                EventType = "MISSING_BOM_TRACE",
                LotNo = finishedLotNo,
                PartNo = partNo,
                SourceName = "MES.FVN_FinishedLotGenealogy",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT=" + finishedLotNo,
                EvidenceStatus = status,
                Subtitle = reason,
                Note = "Đây là cảnh báo thiếu bằng chứng, không phải một sự kiện sản xuất. " + reason,
                SortTime = sortTime,
                SortOrder = 6,
                GroupLot = finishedLotNo
            };
        }

        /// <summary>Node đầu nhóm cây BOM của một LOT thành phẩm; các node linh kiện / vòng đời kho của LOT đó nằm dưới nó.</summary>
        public static TraceTimelineNode ForBomGroup(string finishedLotNo, string finishedPartNo, string siteCode,
            int componentCount, int eventCount, int gapCount, int maxLevel, bool truncated, DateTime sortTime)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.BomGroup,
                Title = "Cây BOM / linh kiện",
                EventType = "BOM_GROUP",
                LotNo = finishedLotNo,
                PartNo = finishedPartNo,
                SourceName = "MES.FVN_FinishedLotGenealogy + MES.FVN_InventoryTransaction",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT TP=" + finishedLotNo,
                EvidenceStatus = "Có cây BOM" + (truncated ? " (BỊ CẮT ở cấp tối đa)" : string.Empty),
                Subtitle = componentCount + " LOT linh kiện/BTP | " + maxLevel + " cấp | " + eventCount + " sự kiện kho" +
                    (gapCount > 0 ? " | " + gapCount + " dòng BOM thiếu LOT" : string.Empty),
                Note = "Bấm vào node này để mở / thu gọn các LOT linh kiện, bán thành phẩm và lịch sử nhập / xuất kho của chúng " +
                    "(theo cây BOM, cha trước con). LOT thành phẩm: " + ValueOrDash(finishedLotNo) + ".",
                SortTime = sortTime,
                SortOrder = 1,
                GroupLot = finishedLotNo,
                IsGroupHeader = true
            };
        }

        /// <summary>Cảnh báo cây BOM bị cắt ở cấp tối đa nhưng LOT ở cấp đó vẫn còn linh kiện bên dưới.</summary>
        public static TraceTimelineNode BomTruncated(string finishedLotNo, string partNo, string siteCode, int maxLevels, int lotCount, DateTime sortTime)
        {
            string reason = "Cây BOM chỉ được bung tối đa " + maxLevels + " cấp; còn " + lotCount +
                " LOT ở cấp cuối có linh kiện bên dưới chưa hiển thị. Danh sách linh kiện KHÔNG đầy đủ.";
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "Cây BOM bị cắt",
                EventType = "BOM_TRUNCATED",
                LotNo = finishedLotNo,
                PartNo = partNo,
                SourceName = "MES.FVN_FinishedLotGenealogy",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT=" + finishedLotNo,
                EvidenceStatus = "Cây BOM không đầy đủ",
                Subtitle = reason,
                Note = "Đây là cảnh báo thiếu bằng chứng, không phải một sự kiện. " + reason,
                SortTime = sortTime,
                SortOrder = 6,
                GroupLot = finishedLotNo
            };
        }

        /// <summary>Lineage tách/ghép tem của cùng một MaterialLot; không phải movement tồn kho.</summary>
        public static TraceTimelineNode ForComponentHandlingUnitSplitMerge(
            string finishedLotNo, string siteCode, ComponentBomTraceRow lot,
            ComponentLotEventRow e, DateTime sortTime)
        {
            bool split = string.Equals(e.OperationType, "SPLIT", StringComparison.OrdinalIgnoreCase);
            string title = split ? "Tách thùng linh kiện" : "Ghép thùng linh kiện";
            bool unified = e.HuOperationId.HasValue;
            string opNo = unified ? e.HuOperationId.Value.ToString() : (e.SplitMergeId.HasValue ? e.SplitMergeId.Value.ToString() : "-");
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.StockOther,
                Title = title,
                EventType = split ? "COMPONENT_SPLIT" : "COMPONENT_MERGE",
                EventTime = e.EventTime,
                LotNo = lot.ComponentLotNo,
                PartNo = lot.ComponentPartNo,
                Quantity = e.Quantity,
                DocumentNo = (unified ? "Chứng từ HU #" : "Thao tác #") + opNo,
                UserName = e.ActorCode,
                QrCode = e.HandlingUnitQr,
                SourceName = unified ? "MES.FVN_HandlingUnitOperation + FVN_HandlingUnitOperationLine"
                    : "MES.FVN_HandlingUnitMaterialEvent + FVN_HandlingUnitSplitMergeLine",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | MaterialLotId=" + e.MaterialLotId +
                    (unified ? " | OperationId=" : " | SplitMergeId=") + opNo +
                    " | HU=" + ValueOrDash(e.HandlingUnitCode) + " | " + ValueOrDash(e.LineRole),
                EvidenceStatus = "Có lineage thùng " + (split ? "tách" : "ghép"),
                Subtitle = "Thùng hiện tại: " + ValueOrDash(e.HandlingUnitCode) + " [" + ValueOrDash(e.HandlingUnitQr) + "]" +
                    " | Vai trò: " + ValueOrDash(e.LineRole) + " | SL: " + e.Quantity.ToString("N0") +
                    " | Thùng đối ứng: " + ValueOrDash(e.PeerHandlingUnits) +
                    (string.IsNullOrEmpty(e.HuLotBreakdown) ? string.Empty : " | Chi tiết LOT trong thùng: " + e.HuLotBreakdown),
                Note = "Tách/ghép chỉ thay đổi cấp HandlingUnit. MaterialLotId và tồn kho canonical không đổi; sự kiện SPLIT_OUT/SPLIT_IN hoặc MERGE_OUT/MERGE_IN cho phép truy ngược thùng nguồn và thùng đích.",
                SortTime = sortTime,
                SortOrder = 10,
                GroupLot = finishedLotNo,
                BomSeq = lot.BomSeq,
                BomLevel = lot.LevelNo,
                Collapsible = true
            };
        }

        /// <summary>Liên kết giao bù ở cấp phiếu; không vẽ cạnh N x M khi cả hai phía có nhiều LOT.</summary>
        /// <summary>Liên kết giao bù theo dòng trả khi có khóa; nếu thiếu khóa chỉ hiển thị tập LOT ở cấp phiếu.</summary>
        public static TraceTimelineNode ForLotReplacement(
            string finishedLotNo, string siteCode, ComponentBomTraceRow lot,
            ComponentLotReplacementLink link, bool isOriginal)
        {
            string originals = string.Join(", ", link.OriginalLotNos ?? new List<string>());
            string replacements = string.Join(", ", link.ReplacementLotNos ?? new List<string>());
            bool exact = string.Equals(link.Confidence, "EXACT", StringComparison.OrdinalIgnoreCase);
            bool lineLinked = string.Equals(link.LinkScope, "LINE", StringComparison.OrdinalIgnoreCase) && link.ReturnLineId.HasValue && exact;
            string scopeLabel = lineLinked ? "Dòng trả #" + link.ReturnLineId.Value : "Phiếu trả #" + link.ReturnTicketId;
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.StockOther,
                Title = lineLinked ? "LOT giao bù theo dòng trả" : "LOT giao bù theo phiếu",
                EventType = "LOT_REPLACEMENT",
                EventTime = link.EventAt,
                LotNo = lot.ComponentLotNo,
                PartNo = lot.ComponentPartNo,
                Quantity = isOriginal ? link.ReturnedQty : link.ReplacementQty,
                DocumentNo = "Phiếu trả #" + link.ReturnTicketId + (lineLinked ? " / Dòng #" + link.ReturnLineId.Value : string.Empty),
                SourceName = "MES.vw_FVN_LotReplacementTicketLot",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | ReturnTicketId=" + link.ReturnTicketId +
                    " | ReturnLineId=" + (link.ReturnLineId.HasValue ? link.ReturnLineId.Value.ToString() : "-") +
                    " | LinkScope=" + ValueOrDash(link.LinkScope) + " | PartNo=" + ValueOrDash(link.PartNo),
                EvidenceStatus = lineLinked ? "EXACT theo dòng trả" : exact ? "EXACT ở cấp phiếu" : "TICKET_LEVEL_AMBIGUOUS",
                Subtitle = scopeLabel + " | LOT gốc {" + originals + "} → LOT giao bù {" + replacements + "}" +
                    " | SL trả " + link.ReturnedQty.ToString("N0") + " | SL giao bù " + link.ReplacementQty.ToString("N0"),
                Note = lineLinked
                    ? "Liên kết giao bù được nối bằng PhieuTraHangCTId; không suy diễn cạnh LOT chéo."
                    : exact
                        ? "Liên kết cấp phiếu có một phía chỉ gồm một LOT. Có thể xác định tập LOT gốc và tập LOT giao bù cùng tổng số lượng, nhưng không suy diễn phân bổ từng LOT khi phía còn lại có nhiều LOT."
                        : "Không có khóa dòng trả duy nhất; cả hai phía có nhiều LOT. Chỉ hiển thị quan hệ ở cấp phiếu; tuyệt đối không tạo các cạnh chéo N×M.",
                SortTime = link.EventAt ?? DateTime.MaxValue,
                SortOrder = 11,
                GroupLot = finishedLotNo,
                BomSeq = lot.BomSeq,
                BomLevel = lot.LevelNo,
                Collapsible = true
            };
        }

        /// <summary>
        /// Giao bù linh kiện từ NCC: lot gốc đã xuất trả NCC (192) và lot NCC giao bù nhập lại.
        /// Cạnh gốc ↔ bù chỉ có khi kho đã xác nhận phân bổ (EXACT); chưa phân bổ thì chỉ ghi nhận ở chính lot đó.
        /// </summary>
        public static TraceTimelineNode ForComponentSupplierReplacement(
            string finishedLotNo, string siteCode, ComponentBomTraceRow lot,
            ComponentLotEventRow e, DateTime sortTime)
        {
            string role = e.SupplierReplacementRole ?? string.Empty;
            bool exact = string.Equals(e.LinkConfidence, "EXACT", StringComparison.OrdinalIgnoreCase);
            string title;
            string evidence;
            string note;
            switch (role.ToUpperInvariant())
            {
                case "ORIGINAL":
                    title = "Hàng lỗi được NCC giao bù";
                    evidence = "Phân bổ giao bù đã xác nhận (EXACT)";
                    note = "LOT này đã xuất trả NCC. Lot giao bù được nối bằng dòng phân bổ do kho xác nhận, không suy đoán theo phiếu.";
                    break;
                case "REPLACEMENT":
                    title = "Hàng NCC giao bù nhập kho";
                    evidence = "Phân bổ giao bù đã xác nhận (EXACT)";
                    note = "LOT này là hàng NCC giao bù. NCC giao gộp nhiều lỗi một lượt; số lượng bù cho từng lot gốc lấy từ bảng phân bổ.";
                    break;
                case "PENDING":
                    title = "Hàng giao bù NCC chờ phân bổ";
                    evidence = "Đã nhập, chưa phân bổ về lot gốc (PENDING_ALLOCATION)";
                    note = "Hàng đã nhập kho trong đợt giao bù nhưng kho chưa phân bổ vào dòng lỗi nào, nên chưa nối được về lot gốc.";
                    break;
                default:
                    title = "Còn nợ giao bù từ NCC";
                    evidence = "Chưa nhận đủ hàng bù (OUTSTANDING_DEBT)";
                    note = "LOT này đã xuất trả NCC và vẫn còn số lượng chưa được giao bù.";
                    break;
            }
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.StockOther,
                Title = title,
                EventType = "COMPONENT_SUPPLIER_REPLACEMENT",
                EventTime = e.EventTime,
                LotNo = lot.ComponentLotNo,
                PartNo = lot.ComponentPartNo,
                Quantity = e.Quantity,
                DocumentNo = !string.IsNullOrWhiteSpace(e.DeliveryNoteNo) ? e.DeliveryNoteNo : e.ReferenceNo,
                UserName = e.ActorCode,
                SourceName = "MES.FVN_ComponentSupplierReplacementAllocation / Receipt / vw_FVN_ComponentSupplierReplacementDebt",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | MaterialLotId=" + e.MaterialLotId +
                    " | Role=" + ValueOrDash(role) + " | AllocationId=" + (e.AllocationId.HasValue ? e.AllocationId.Value.ToString() : "-") +
                    " | PeerMaterialLotId=" + (e.PeerMaterialLotId.HasValue ? e.PeerMaterialLotId.Value.ToString() : "-"),
                EvidenceStatus = evidence,
                Subtitle = "NCC: " + ValueOrDash(e.SupplierCode) + " | Phiếu giao: " + ValueOrDash(e.DeliveryNoteNo) +
                    " | Phiếu NG: " + ValueOrDash(e.ReferenceNo) + " | SL: " + e.Quantity.ToString("N0") +
                    (exact ? " | LOT đối ứng: " + ValueOrDash(e.PeerLotNo) : string.Empty),
                Note = note + " Sự kiện không tạo InventoryTransaction mới; tồn kho đã ghi ở bước xuất trả NCC và nhập hàng bù.",
                SortTime = sortTime,
                SortOrder = 12,
                GroupLot = finishedLotNo,
                BomSeq = lot.BomSeq,
                BomLevel = lot.LevelNo,
                Collapsible = true
            };
        }

        /// <summary>Sự kiện kho (nhập / xuất ra SX / hoàn trả...) của một LOT linh kiện hoặc bán thành phẩm trong cây BOM.</summary>
        /// <summary>NG được phát hiện sau tiêu hao: sự kiện genealogy, không phải movement tồn kho.</summary>
        public static TraceTimelineNode ForComponentNgAfterConsume(
            string finishedLotNo, string siteCode, ComponentBomTraceRow lot,
            ComponentLotEventRow e, DateTime sortTime)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.StockOther,
                Title = "NG linh kiện sau tiêu hao",
                EventType = "COMPONENT_NG_AFTER_CONSUME",
                EventTime = e.EventTime,
                LotNo = lot.ComponentLotNo,
                PartNo = lot.ComponentPartNo,
                Quantity = e.Quantity,
                DocumentNo = e.ReferenceNo,
                UserName = e.ActorCode,
                SourceName = "MES.FVN_ComponentNgReturnLine (SourceType=CONSUMED_TRACED)",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT linh kiện=" + lot.ComponentLotNo +
                    " | ParentLot=" + ValueOrDash(lot.ParentLotNo) + " (MaterialLotId=" + lot.ParentLotId + ")" +
                    " | ProductionLotId=" + (e.ProductionLotId.HasValue ? e.ProductionLotId.Value.ToString() : "-") +
                    " | AffectedParentMaterialLotId=" + (e.AffectedParentMaterialLotId.HasValue ? e.AffectedParentMaterialLotId.Value.ToString() : "-") +
                    " | ConsumeEventId=" + (e.ConsumeEventId.HasValue ? e.ConsumeEventId.Value.ToString() : "-"),
                EvidenceStatus = "NG sau tiêu hao có liên kết genealogy",
                Subtitle = "Phiếu NG: " + ValueOrDash(e.ReferenceNo) + " | SL NG: " + e.Quantity.ToString("N0") +
                    " | LOT sản xuất bị ảnh hưởng: " + ValueOrDash(lot.ParentLotNo) +
                    " (ProductionLotId=" + (e.ProductionLotId.HasValue ? e.ProductionLotId.Value.ToString() : "-") + ") " +
                    "| LOT linh kiện đã NG: " + lot.ComponentLotNo,
                Note = "Sự kiện này không tạo InventoryTransaction và không làm thay đổi tồn kho PART/WIP. Nó ghi nhận linh kiện đã tiêu hao vào đúng ProductionLotId; ConsumeEventId liên kết sự kiện tiêu hao gốc.",
                SortTime = sortTime,
                SortOrder = 9,
                GroupLot = finishedLotNo,
                BomSeq = lot.BomSeq,
                BomLevel = lot.LevelNo,
                Collapsible = true
            };
        }

        public static TraceTimelineNode ForComponentEvent(string finishedLotNo, string siteCode, ComponentBomTraceRow lot,
            ComponentLotEventRow e, string movementClass, DateTime sortTime, string qr, string customer, string document)
        {
            string title;
            TraceNodeKind kind;
            switch (movementClass)
            {
                case TraceTimelineOrdering.MoveReceipt: title = "Nhập kho LK"; kind = TraceNodeKind.StockIn; break;
                case TraceTimelineOrdering.MoveProduced: title = "Sản xuất BTP"; kind = TraceNodeKind.Production; break;
                case TraceTimelineOrdering.MoveIssueToProduction: title = "Xuất LK ra SX"; kind = TraceNodeKind.StockOut; break;
                case TraceTimelineOrdering.MoveReturn: title = "Hoàn trả LK"; kind = TraceNodeKind.StockIn; break;
                case TraceTimelineOrdering.MoveWarehouseIssue: title = "Xuất kho LK"; kind = TraceNodeKind.StockOut; break;
                case TraceTimelineOrdering.MoveScrap: title = "Hủy LK"; kind = TraceNodeKind.StockOther; break;
                default: title = "Điều chỉnh giảm LK"; kind = TraceNodeKind.StockOther; break;
            }

            string indent = lot.LevelNo > 1 ? new string(' ', (lot.LevelNo - 1) * 2) + "└ " : string.Empty;
            string doc = !string.IsNullOrWhiteSpace(e.ReceiptNo) ? e.ReceiptNo
                : !string.IsNullOrWhiteSpace(e.VoucherNo) ? e.VoucherNo
                : e.ReferenceNo;
            string supplier = !string.IsNullOrWhiteSpace(e.SupplierName) ? e.SupplierName
                : (!string.IsNullOrWhiteSpace(lot.SupplierName) ? lot.SupplierName : lot.SupplierCode);

            string subtitle = "Phiếu: " + ValueOrDash(doc) + " | SL: " + e.Quantity.ToString("N0") + " " + e.UomCode +
                " | " + ValueOrDash(e.FromLocation) + " → " + ValueOrDash(e.ToLocation);
            if (movementClass == TraceTimelineOrdering.MoveReceipt)
                subtitle += " | PO: " + ValueOrDash(e.PurchaseOrderNo) + " | NCC: " + ValueOrDash(supplier) + " | LOT NCC: " + ValueOrDash(lot.SupplierLotNo);

            return new TraceTimelineNode
            {
                Kind = kind,
                Title = indent + title + ": " + ValueOrDash(lot.ComponentPartNo),
                EventType = "COMPONENT_" + movementClass,
                EventTime = e.EventTime,
                LotNo = lot.ComponentLotNo,
                PartNo = lot.ComponentPartNo,
                Quantity = e.Quantity,
                FromLocation = e.FromLocation,
                ToLocation = e.ToLocation,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = string.IsNullOrWhiteSpace(doc) ? document : doc,
                UserName = e.ActorCode,
                SourceName = "MES.FVN_InventoryTransaction (+ FVN_MaterialReceipt / FVN_PurchaseOrder / FVN_WhComponentVoucher)",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | LOT TP=" + finishedLotNo + " | LOT LK=" + lot.ComponentLotNo +
                    " | " + e.MovementType + "/" + ValueOrDash(e.ReferenceType) + " | " + e.EventTime.ToString("O"),
                EvidenceStatus = "Có giao dịch kho của LOT linh kiện",
                Subtitle = subtitle,
                Note = "Giao dịch kho thật của LOT linh kiện (không phải thời điểm tiêu hao). Loại: " + e.MovementType +
                    " / " + ValueOrDash(e.ReferenceType) + " | Trạng thái: " + ValueOrDash(e.FromStockState) + " → " + ValueOrDash(e.ToStockState) +
                    Environment.NewLine + "Phiếu nhập: " + ValueOrDash(e.ReceiptNo) + " | Phiếu xuất/hoàn trả: " + ValueOrDash(e.VoucherNo) +
                    " | Tham chiếu: " + ValueOrDash(e.ReferenceNo) + " | PO: " + ValueOrDash(e.PurchaseOrderNo) +
                    Environment.NewLine + "Nhà cung cấp: " + ValueOrDash(supplier) + " | LOT NCC: " + ValueOrDash(lot.SupplierLotNo),
                SortTime = sortTime,
                SortOrder = TraceTimelineOrdering.ComponentEventSortOrder(movementClass),
                GroupLot = finishedLotNo,
                BomSeq = lot.BomSeq,
                BomLevel = lot.LevelNo,
                Collapsible = true
            };
        }

        /// <summary>Sản xuất theo MES (MES.FVN_ProductionLot): nguồn chính; STOCKTP chỉ để đối soát / LOT cũ.</summary>
        public static TraceTimelineNode ForMesProduction(string lotNo, string partNo, ComponentBomTraceResult t,
            string qr, string customer, string document)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Production,
                Title = "Sản xuất (MES)",
                EventType = "PRODUCTION_MES",
                EventTime = t.MesProducedAt,
                LotNo = string.IsNullOrWhiteSpace(t.FinishedLotNo) ? lotNo : t.FinishedLotNo,
                PartNo = string.IsNullOrWhiteSpace(t.FinishedPartNo) ? partNo : t.FinishedPartNo,
                Quantity = t.MesGoodQty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = string.IsNullOrWhiteSpace(t.MesOrderNo) ? document : t.MesOrderNo,
                SourceName = "MES.FVN_ProductionLot + FVN_ProductionOrder",
                SourceKey = "Site=" + ValueOrDash(t.SiteCode) + " | LOT=" + t.FinishedLotNo,
                EvidenceStatus = "Có bản ghi sản xuất MES cho LOT",
                Subtitle = "Lệnh SX: " + ValueOrDash(t.MesOrderNo) + " | SL đạt: " + Qty(t.MesGoodQty) + " | NG: " + Qty(t.MesNgQty),
                Note = "Sản xuất theo MES (ProducedAtUtc, GoodQty, NgQty). Đối soát với MES.vw_FVN_FgLotRegister; nếu hai nguồn lệch sẽ có cảnh báo riêng.",
                SortTime = t.MesProducedAt ?? DateTime.MinValue,
                SortOrder = 5,
                GroupLot = string.IsNullOrWhiteSpace(t.FinishedLotNo) ? lotNo : t.FinishedLotNo
            };
        }

        /// <summary>Một lần thực hiện công đoạn của LOT (MES.FVN_ProductionOperationExecution), kèm bàn giao sang công đoạn kế.</summary>
        public static TraceTimelineNode ForOperation(string lotNo, string partNo, string siteCode, ProductionOperationRow op,
            string qr, string customer, string document)
        {
            string transfer = string.IsNullOrEmpty(op.TransferStatus)
                ? (op.IsFinalOutput ? "công đoạn cuối" : "chưa bàn giao")
                : op.TransferStatus + (op.TransferMode.Length > 0 ? "/" + op.TransferMode : string.Empty)
                    + (op.TransferQty.HasValue ? " " + Qty(op.TransferReceivedQty ?? 0m) + "/" + Qty(op.TransferQty) : string.Empty);
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Production,
                Title = "Công đoạn " + op.OperationNo + (op.OperationName.Length > 0 ? " - " + op.OperationName : string.Empty),
                EventType = "PRODUCTION_OPERATION",
                EventTime = op.CompletedAt,
                LotNo = lotNo,
                PartNo = partNo,
                Quantity = op.GoodQty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = document,
                UserName = op.OperatorCode,
                SourceName = "MES.FVN_ProductionOperationExecution",
                SourceKey = "Site=" + ValueOrDash(siteCode) + " | ExecutionId=" + op.OperationExecutionId,
                EvidenceStatus = "Có bản ghi công đoạn MES",
                Subtitle = "Bước " + op.SequenceNo + " | Vào: " + Qty(op.InputQty) + " | Đạt: " + Qty(op.GoodQty) + " | NG: " + Qty(op.NgQty)
                    + " | Bàn giao: " + transfer,
                Note = (op.StartedAt.HasValue ? "Bắt đầu " + op.StartedAt.Value.ToString("dd/MM/yyyy HH:mm") + ". " : string.Empty)
                    + (string.IsNullOrWhiteSpace(op.Remarks) ? string.Empty : "Ghi chú: " + op.Remarks),
                SortTime = op.CompletedAt,
                SortOrder = 5,
                GroupLot = lotNo
            };
        }

        /// <summary>QR được ghép vào phiếu giao bằng heuristic (không có khóa) và LOT trên QR không thuộc phiếu: có thể ghép nhầm.</summary>
        public static TraceTimelineNode QrLinkUncertain(DeliveryTraceRow row)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "QR có thể ghép nhầm phiếu",
                EventType = "QR_LINK_UNCERTAIN",
                EventTime = row.QrScanDate,
                QrCode = row.QRCode,
                CustomerName = row.CustomerName,
                DocumentNo = row.DocumentNo,
                SourceName = "dbo.LUUDOCQRCODE ↔ dbo.FVN_LUUPHIEUGIAOHANG",
                SourceKey = "QR=" + ValueOrDash(row.QRCode),
                EvidenceStatus = "LOT trên QR không nằm trong LOT của phiếu",
                Subtitle = "LOT trên QR: " + ValueOrDash(row.QrLotNo) + " | LOT phiếu: " + ValueOrDash(row.LotNoRaw),
                Note = "LUUDOCQRCODE không có khóa tới phiếu giao; QR được ghép theo nhà máy + mã hàng + ngày + cửa/giờ nên có thể trúng nhầm dòng. " +
                    "Số lượng, LOT và vòng đời bên dưới vẫn lấy theo LOT của PHIẾU, không theo QR.",
                SortTime = row.QrScanDate ?? DateTime.MinValue,
                SortOrder = 1
            };
        }

        /// <summary>Cảnh báo STOCKTP và MES lệch ngày hoặc số lượng sản xuất của cùng một LOT.</summary>
        public static TraceTimelineNode ProductionMismatch(string lotNo, string partNo, string detail, DateTime sortTime)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "Lệch số liệu sản xuất",
                EventType = "PRODUCTION_SOURCE_MISMATCH",
                LotNo = lotNo,
                PartNo = partNo,
                SourceName = "MES.vw_FVN_FgLotRegister <> MES.FVN_ProductionLot",
                SourceKey = "LOT=" + lotNo,
                EvidenceStatus = "Hai nguồn sản xuất không khớp",
                Subtitle = detail,
                Note = "Đây là cảnh báo đối soát, không phải một sự kiện sản xuất. " + detail,
                SortTime = sortTime,
                SortOrder = 6,
                GroupLot = lotNo
            };
        }

        /// <summary>Nhập kho thành phẩm thành node riêng (trước đây chỉ nằm trong Subtitle của node Sản xuất).</summary>
        public static TraceTimelineNode ForFinishedGoodsReceipt(string lotNo, ProductionLotTraceRow prod,
            string qr, string customer, string document)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.StockIn,
                Title = "Nhập kho TP",
                EventType = "FG_RECEIPT",
                EventTime = prod.ReceivedDate,
                LotNo = prod.Lot,
                PartNo = prod.PartNo,
                Quantity = prod.ReceivedQty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = document,
                SourceName = "MES.vw_FVN_FgLotRegister (NGAYNHAP / SLNHAP)",
                SourceKey = "LOT=" + prod.Lot,
                EvidenceStatus = "Có ngày nhập thành phẩm theo STOCKTP",
                Subtitle = "SL nhập TP: " + Qty(prod.ReceivedQty) + " | SL SX: " + Qty(prod.ProducedQty),
                Note = "Ngày / số lượng nhập kho thành phẩm theo STOCKTP. Giao dịch nhập kho chi tiết (nếu có) nằm ở các node \"Nhập kho\" của lịch sử kho.",
                SortTime = prod.ReceivedDate ?? DateTime.MaxValue,
                SortOrder = 8
            };
        }

        /// <summary>
        /// Số dư theo LOT. <paramref name="rec"/> != null: đã đối soát hoàn trả / loại bỏ (SX − giao + khách trả − loại bỏ);
        /// rec == null: nguồn hoàn trả không đọc được, chỉ là số tham chiếu SX − giao.
        /// </summary>
        public static TraceTimelineNode LotBalance(string lotNo, string partNo, decimal? produced, decimal? delivered,
            int deliveryCount, string producedSource, LotReconciliation rec)
        {
            bool reconciled = rec != null;
            decimal returned = reconciled ? rec.ReturnedQty : 0m;
            decimal scrapped = reconciled ? rec.ScrapQty : 0m;
            decimal? remaining = reconciled
                ? TraceTimelineOrdering.ReconciledQty(produced, delivered, returned, scrapped)
                : TraceTimelineOrdering.RemainingQty(produced, delivered);

            string status = !remaining.HasValue ? "Không có số lượng sản xuất để tính số dư"
                : remaining.Value < 0 ? "SỐ DƯ ÂM (giao vượt số sản xuất) - cần đối soát"
                : reconciled ? "Số dư đối soát theo LOT" : "Số dư tham chiếu (chưa đối soát hoàn trả)";

            string subtitle = "SX: " + Qty(produced) + " | Đã giao: " + Qty(delivered) + " (" + deliveryCount + " phiếu)";
            if (reconciled)
                subtitle += " | Khách trả: " + Qty(returned) + " | Loại bỏ: " + Qty(scrapped);
            subtitle += " | Còn lại: " + Qty(remaining);

            var note = new System.Text.StringBuilder();
            note.Append("Số lượng sản xuất lấy từ ").Append(producedSource)
                .Append("; đã giao = tổng trên mọi phiếu giao có LOT này (không giới hạn ngày). ");
            if (reconciled)
            {
                note.Append("Khách trả = phiếu trả hàng nguồn Khách trả (chưa hủy), ")
                    .Append(rec.ReturnTicketCount).Append(" phiếu; loại bỏ = QC ban đầu đã xác nhận của phiếu xử lý bất thường, ")
                    .Append(rec.DefectTicketCount).Append(" phiếu. ");
                if (rec.NgQty > 0m || rec.ReworkQty > 0m)
                    note.Append("Tham khảo QC: NG ").Append(Qty(rec.NgQty)).Append(", rework ").Append(Qty(rec.ReworkQty))
                        .Append(" (hàng rework / giao bù chạy theo LOT khác nên chưa nối về LOT này). ");
                note.Append("Độ chắc chắn liên kết: ").Append(rec.LinkedByMaterialLotId)
                    .Append(" dòng liên kết MaterialLotId (chắc chắn), ")
                    .Append(rec.LinkedByLotText).Append(" dòng chỉ khớp chuỗi LOT (không phải khóa chắc chắn). ");
                if (rec.AmbiguousReturnLines > 0)
                    note.Append("CÓ ").Append(rec.AmbiguousReturnLines)
                        .Append(" dòng trả hàng ghi LOT ghép không tách được số lượng - KHÔNG được cộng vào số dư. ");
                note.Append("Đây là số đối soát theo chứng từ, không phải tồn kho hệ thống.");
            }
            else
            {
                note.Append("KHÔNG đọc được nguồn hoàn trả / loại bỏ (bảng phiếu chưa có hoặc lỗi truy vấn) nên số dư CHƯA trừ NG và hàng hoàn trả: ")
                    .Append("chỉ là số tham chiếu, không phải tồn kho thực tế.");
            }

            return new TraceTimelineNode
            {
                Kind = remaining.HasValue && remaining.Value < 0 ? TraceNodeKind.Missing : TraceNodeKind.StockOther,
                Title = "Số dư LOT",
                EventType = "LOT_BALANCE",
                LotNo = lotNo,
                PartNo = partNo,
                Quantity = remaining,
                SourceName = producedSource + " + LUUPHIEUGIAOHANG" + (reconciled ? " + PhieuTraHangCT + PhieuXuLyBatThuongAffectedLot" : string.Empty),
                SourceKey = "LOT=" + lotNo,
                EvidenceStatus = status,
                Subtitle = subtitle,
                Note = note.ToString(),
                SortTime = DateTime.MaxValue,
                SortOrder = 25
            };
        }

        public static TraceTimelineNode MissingProduction(string lotNo, string partNo, decimal? qty, string qr, string customer, string document)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "Thiếu dữ liệu sản xuất",
                EventType = "MISSING_PRODUCTION",
                EventTime = null,
                LotNo = lotNo,
                PartNo = partNo,
                Quantity = qty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = document,
                SourceName = "dbo.STOCKTP (cột sản xuất)",
                SourceKey = "LOT=" + lotNo,
                EvidenceStatus = "Thiếu bằng chứng sản xuất",
                Subtitle = "Không có bản ghi STOCKTP khớp LOT này (khóa 13/20 ký tự)",
                Note = "Đây là cảnh báo thiếu bằng chứng, không phải một sự kiện sản xuất.",
                SortTime = DateTime.MinValue,
                SortOrder = 19
            };
        }

        public static TraceTimelineNode MissingStockHistory(string lotNo, string partNo, decimal? qty, string qr, string customer, string document)
        {
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.Missing,
                Title = "Thiếu lịch sử kho",
                EventType = "MISSING_STOCK_HISTORY",
                EventTime = null,
                LotNo = lotNo,
                PartNo = partNo,
                Quantity = qty,
                QrCode = qr,
                CustomerName = customer,
                DocumentNo = document,
                SourceName = "dbo.StockHistory (sp_GetStockHistory)",
                SourceKey = "LOT=" + lotNo,
                EvidenceStatus = "Thiếu bằng chứng lịch sử",
                Subtitle = "Chưa truy xuất được bản ghi nhập/xuất kho cho LOT này",
                Note = "Đây là cảnh báo thiếu bằng chứng, không phải một giao dịch kho. Không suy diễn từ STOCKTP hoặc tồn kho hiện tại.",
                SortTime = DateTime.MaxValue,
                SortOrder = 20
            };
        }

        /// <summary>Bảng nguồn của từng loại sự kiện phiếu hàng lỗi (hiển thị ở chi tiết node để đối chiếu).</summary>
        private static string DefectEventSource(string actionType)
        {
            switch ((actionType ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "XLBT_LAP_PHIEU_TRA": return "dbo.FVN_PhieuTraHang / FVN_PhieuTraHangCT";
                case "XLBT_TRUY_VET_LOT": return "dbo.FVN_PhieuXuLyBatThuongAffectedLot";
                case "XLBT_QC_BAN_DAU": return "dbo.FVN_PhieuXuLyBatThuongQCInitial";
                case "XLBT_GIAO_SX": return "dbo.FVN_TraHangQTChungGiao";
                case "XLBT_QC_CUOI": return "dbo.FVN_TraHangQTChungQC";
                default: return "dbo.FVN_PhieuXuLyBatThuong";
            }
        }

        /// <summary>
        /// Sự kiện của phiếu trả / phiếu xử lý bất thường (lập phiếu, truy vết LOT, QC, giao sản xuất, hủy).
        /// Đây KHÔNG phải giao dịch nhập/xuất kho nên không gắn nhãn "Kho:" và không có vị trí nhập/xuất.
        /// </summary>
        private static TraceTimelineNode ForDefectTicket(ItemHistoryRow row, string requestedLot, string customer, string document)
        {
            string label = row.DefectEventLabel;
            return new TraceTimelineNode
            {
                Kind = TraceNodeKind.StockOther,
                Title = "Phiếu hàng lỗi: " + ValueOrDash(label),
                EventType = row.ActionType,
                EventTime = row.EventTime,
                LotNo = row.LotNo,
                PartNo = row.ItemCode,
                Quantity = row.Quantity,
                FromLocation = row.FromLocation,
                ToLocation = row.ToLocation,
                QrCode = row.QrCode,
                CustomerName = customer,
                DocumentNo = string.IsNullOrWhiteSpace(row.DocumentNo) ? document : row.DocumentNo,
                UserName = row.UserName,
                SourceName = DefectEventSource(row.ActionType),
                SourceKey = "LOT=" + requestedLot + " | Phiếu=" + ValueOrDash(row.DocumentNo) +
                    " | " + (row.EventTime.HasValue ? row.EventTime.Value.ToString("O") : "no-time"),
                EvidenceStatus = "Có bản ghi phiếu xử lý hàng lỗi",
                Subtitle = "Phiếu: " + ValueOrDash(row.DocumentNo) + " | SL: " + row.Quantity.ToString("N0") +
                    (string.IsNullOrWhiteSpace(row.Note) ? string.Empty : " | " + row.Note.Trim()),
                Note = "Sự kiện của phiếu xử lý hàng lỗi (không phải giao dịch nhập/xuất kho)." +
                    (string.IsNullOrWhiteSpace(row.Note) ? string.Empty : Environment.NewLine + row.Note.Trim()),
                SortTime = row.EventTime ?? DateTime.MaxValue,
                SortOrder = 10
            };
        }

        public static TraceTimelineNode ForStock(ItemHistoryRow row, string requestedLot, string customer, string document)
        {
            if (row.IsDefectTicketEvent)
                return ForDefectTicket(row, requestedLot, customer, document);

            TraceNodeKind kind = row.Direction == "Nhập" ? TraceNodeKind.StockIn
                : row.Direction == "Xuất" ? TraceNodeKind.StockOut
                : TraceNodeKind.StockOther;
            return new TraceTimelineNode
            {
                Kind = kind,
                Title = (row.Direction == "Khác" ? "Kho" : row.Direction + " kho") + ": " + ValueOrDash(row.ActionType),
                EventType = row.ActionType,
                EventTime = row.EventTime,
                LotNo = row.LotNo,
                PartNo = row.ItemCode,
                Quantity = row.Quantity,
                FromLocation = row.FromLocation,
                ToLocation = row.ToLocation,
                QrCode = row.QrCode,
                CustomerName = customer,
                DocumentNo = string.IsNullOrWhiteSpace(row.DocumentNo) ? document : row.DocumentNo,
                UserName = row.UserName,
                SourceName = "dbo.StockHistory (sp_GetStockHistory)",
                SourceKey = "LOT=" + requestedLot + " | Phiếu=" + ValueOrDash(row.DocumentNo) +
                    " | " + (row.EventTime.HasValue ? row.EventTime.Value.ToString("O") : "no-time"),
                EvidenceStatus = "Có bản ghi lịch sử kho",
                Subtitle = "SL: " + row.Quantity.ToString("N0") + " | " +
                    ValueOrDash(row.FromLocation) + " → " + ValueOrDash(row.ToLocation),
                Note = "Sự kiện lấy từ read model lịch sử kho. Không coi tồn kho hiện tại là bằng chứng lịch sử.",
                SortTime = row.EventTime ?? DateTime.MaxValue,
                SortOrder = 10
            };
        }
    }
}
