using System;
using System.Collections.Generic;
using System.Text;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using System.Windows.Forms;

namespace PCTP.Shared.MesControls
{
    /// <summary>
    /// Việt hoá tiêu đề cột lưới dùng chung: cột nào vẫn mang tiêu đề mặc định (tên field tiếng Anh do DevExpress sinh ra)
    /// và có trong từ điển thì được đổi sang tiếng Việt. Cột đã được form đặt tiêu đề riêng thì giữ nguyên.
    /// Dùng: new GridView(grid) → FvnGridLocalizer.Attach(new GridView(grid)).
    /// </summary>
    public static class FvnGridLocalizer
    {
        private static readonly Dictionary<string, string> Captions = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            // Cột Kho linh kiện / điều chuyển LOT.
            { "PartArea", "Loại khu vực" }, { "UnitMeas", "ĐVT" }, { "MaterialLotId", "Mã LOT hệ thống" },
            { "ComponentLotTransferId", "Mã dòng điều chuyển" },
            { "FifoDate", "Ngày nhập / FIFO" }, { "TemCount", "Số tem HU" }, { "TransferNo", "Số phiếu" },
            { "TransferredBy", "Người chuyển" }, { "TransferredAtUtc", "Thời gian chuyển (UTC)" },
            { "FromSlot", "Từ slot" }, { "ToSlot", "Đến slot" },
            // Định danh / mã
            { "Id", "Mã" }, { "SiteCode", "Site" }, { "SiteName", "Tên Site" }, { "PlantCode", "Mã nhà máy" },
            { "ComponentRequestId", "Mã phiếu" }, { "ComponentRequestLineId", "Mã dòng phiếu" },
            { "ComponentDemandId", "Mã nhu cầu" }, { "ComponentDemandLineId", "Mã dòng nhu cầu" },
            { "ComponentDemandReviewId", "Mã rà soát nhu cầu" }, { "ComponentDemandReviewLineId", "Mã dòng rà soát" },
            { "ComponentLotId", "Mã lot linh kiện" }, { "ComponentPalletId", "Mã pallet linh kiện" },
            { "ComponentLotCombineId", "Mã ghép lot" }, { "ProductionPlanId", "Mã kế hoạch" },
            { "ProductionPlanLineId", "Mã dòng kế hoạch" }, { "ProductionOrderId", "Mã lệnh sản xuất" },
            { "ProductionLotId", "Mã lot sản xuất" }, { "HandlingUnitId", "Mã thùng" }, { "WarehouseId", "Mã kho" },
            { "SlotId", "Mã slot" }, { "SlotLotId", "Mã lot trong slot" }, { "LocationId", "Mã vị trí" }, { "RackId", "Mã kệ" },
            { "PurchaseOrderId", "Mã đơn mua" }, { "PurchaseOrderLineId", "Mã dòng đơn mua" }, { "StocktakeId", "Mã phiếu kiểm kê" },
            { "StocktakeLineId", "Mã dòng kiểm kê" }, { "NgReturnId", "Mã phiếu trả NG" }, { "NgReturnLineId", "Mã dòng trả NG" },
            { "ReceiptId", "Mã phiếu nhận" }, { "TransferId", "Mã phiếu chuyển" }, { "RequestId", "Mã yêu cầu" },
            { "IssueLineId", "Mã dòng xuất" }, { "OperationId", "Mã công đoạn" }, { "RuleId", "Mã quy tắc" },
            // Số chứng từ
            { "RequestNo", "Số phiếu yêu cầu" }, { "PlanNo", "Số kế hoạch" }, { "OrderNo", "Số đơn hàng" },
            { "PurchaseOrderNo", "Số đơn mua" }, { "ReceiptNo", "Số phiếu nhận" }, { "ReturnNo", "Số phiếu trả" },
            { "IssueNo", "Số phiếu xuất" }, { "VoucherNo", "Số chứng từ" }, { "NgReturnNo", "Số phiếu trả NG" },
            { "DefectTicketNo", "Số phiếu lỗi" }, { "LocationNo", "Vị trí" }, { "OperationNo", "Công đoạn" },
            { "LineNo", "Số dòng" }, { "LotNo", "Số lot" }, { "InternalLotNo", "Lot nội bộ" }, { "ProductionLotCode", "Mã lot sản xuất" },
            // Hàng hoá
            { "PartNo", "Mã hàng" }, { "ItemCode", "Mã hàng" }, { "ItemName", "Tên hàng" }, { "PartDescription", "Mô tả hàng" },
            { "ProductPartNo", "Mã thành phẩm" }, { "ProductDescription", "Mô tả thành phẩm" },
            { "ComponentPartNo", "Mã linh kiện" }, { "ComponentDescription", "Mô tả linh kiện" },
            { "CustomerPartNo", "Mã hàng khách" }, { "CustomerNo", "Mã khách hàng" }, { "CustomerName", "Tên khách hàng" },
            { "SupplierCode", "Mã nhà cung cấp" }, { "SupplierName", "Nhà cung cấp" }, { "Description", "Mô tả" },
            { "UomCode", "ĐVT" }, { "ModelCode", "Mã model" }, { "FamilyCode", "Nhóm hàng" },
            // Số lượng
            { "Quantity", "Số lượng" }, { "Qty", "SL hệ thống" }, { "PlannedQty", "SL kế hoạch" }, { "RequestedQty", "SL yêu cầu" },
            { "IssuedQty", "SL đã xuất" }, { "OpenQty", "SL còn lại" }, { "OutstandingQty", "SL còn phải cấp" },
            { "ReceivedQty", "SL đã nhận" }, { "PostedQty", "SL đã ghi nhận" }, { "RemainingQty", "SL còn thiếu" },
            { "PackedQty", "SL đóng gói" }, { "PendingQty", "SL chờ xử lý" }, { "OrderQty", "SL đặt hàng" },
            { "ScheduledQty", "SL theo lịch" }, { "ApprovedQty", "SL duyệt" }, { "CountedQty", "SL kiểm đếm" },
            { "VarianceQty", "SL chênh lệch" }, { "DiffQty", "SL chênh lệch" }, { "OnHandQty", "SL tồn" },
            { "AvailableQty", "SL khả dụng" }, { "PartStockQty", "Tồn kho PART" }, { "LabelQty", "SL tem" },
            { "GoodQty", "SL đạt" }, { "NgQty", "SL NG" }, { "ProducedQty", "SL đã sản xuất" }, { "TotalQty", "Tổng SL" },
            { "RequiredQty", "SL cần" }, { "ReceiptQty", "SL nhận" }, { "CartonLabelQty", "SL tem thùng" },
            { "WipRemainingQty", "SL WIP còn lại" }, { "PartRemainingQty", "SL PART còn lại" },
            { "ShortClosedQty", "SL đóng thiếu" }, { "UnscheduledReceiptQty", "SL nhận ngoài lịch" },
            { "CurrentQty", "SL hiện tại" }, { "DefaultQty", "SL mặc định" }, { "LineCount", "Số dòng" },
            { "TotalCount", "Tổng số" }, { "PendingCount", "Số chờ xử lý" }, { "SlotCount", "Số slot" }, { "RackCount", "Số kệ" },
            // Trạng thái / thao tác
            { "Status", "Trạng thái" }, { "StatusText", "Trạng thái" }, { "StatusCode", "Mã trạng thái" },
            { "PlanStatus", "Trạng thái kế hoạch" }, { "OrderStatus", "Trạng thái đơn hàng" }, { "LotStatus", "Trạng thái lot" },
            { "ReceiptStatus", "Trạng thái nhận" }, { "ReceiveStatus", "Trạng thái nhận" }, { "PrintStatus", "Trạng thái in" },
            { "HandlingUnitStatus", "Trạng thái thùng" }, { "DeliveryStatus", "Trạng thái giao hàng" },
            { "CheckStatus", "Trạng thái kiểm tra" }, { "MapStatus", "Trạng thái liên kết" }, { "LinkStatus", "Trạng thái liên kết" },
            { "ReplacementStatus", "Trạng thái giao bù" }, { "NgStatus", "Trạng thái NG" }, { "PoStatus", "Trạng thái đơn mua" },
            { "StockState", "Trạng thái tồn" }, { "State", "Trạng thái" }, { "LifecycleState", "Vòng đời" },
            { "IsActive", "Đang dùng" }, { "IsOpen", "Đang mở" }, { "IsPrinted", "Đã in" }, { "IsLate", "Trễ" },
            { "IsRequired", "Bắt buộc" }, { "IsMapped", "Đã liên kết" }, { "IsFrozen", "Đang khóa" }, { "IsReady", "Sẵn sàng" },
            { "IsOccupied", "Đã có hàng" }, { "IsEffective", "Đang hiệu lực" }, { "HasWarning", "Có cảnh báo" },
            { "Warning", "Cảnh báo" }, { "WarningText", "Cảnh báo" }, { "Severity", "Mức độ" }, { "Result", "Kết quả" },
            { "FinalResult", "Kết quả cuối" }, { "Message", "Thông báo" }, { "ErrorMessage", "Thông báo lỗi" }, { "ErrorCode", "Mã lỗi" },
            { "ErrorDetails", "Chi tiết lỗi" }, { "Detail", "Chi tiết" }, { "Details", "Chi tiết" }, { "Reason", "Lý do" },
            { "CancelReason", "Lý do hủy" }, { "WaitingReason", "Lý do chờ" }, { "AdjustmentReason", "Lý do điều chỉnh" },
            { "Note", "Ghi chú" }, { "ShortageNote", "Ghi chú giao bù" }, { "Action", "Thao tác" }, { "ActionName", "Thao tác" },
            { "Completeness", "Đủ / chưa đủ" }, { "RequestType", "Loại phiếu" }, { "SupplyMode", "Nguồn cấp" },
            { "SourceAreaCode", "Khu vực nguồn" }, { "AreaCode", "Khu vực" }, { "AreaName", "Tên khu vực" }, { "FlowStage", "Công đoạn luồng" },
            { "StageText", "Công đoạn" }, { "StageCode", "Mã công đoạn" }, { "OperationName", "Tên công đoạn" },
            // Thời gian / người
            { "CreatedBy", "Người tạo" }, { "RequestedBy", "Người yêu cầu" }, { "IssuedBy", "Người xuất" }, { "ReleasedBy", "Người phát hành" },
            { "CreatedAtUtc", "Tạo lúc (UTC)" }, { "RequestedAtUtc", "Yêu cầu lúc (UTC)" }, { "NeededAtUtc", "Cần lúc (UTC)" },
            { "ClosedAtUtc", "Đóng lúc (UTC)" }, { "IssuedAtUtc", "Xuất lúc (UTC)" }, { "ReceivedAtUtc", "Nhận lúc (UTC)" },
            { "StartedAtUtc", "Bắt đầu lúc (UTC)" }, { "CompletedAtUtc", "Hoàn tất lúc (UTC)" }, { "VoidedAtUtc", "Hủy lúc (UTC)" },
            { "ChangedAtUtc", "Thay đổi lúc (UTC)" }, { "LoggedAtUtc", "Ghi nhận lúc (UTC)" }, { "LastPostedAtUtc", "Ghi nhận gần nhất (UTC)" },
            { "FirstPrintedAtUtc", "In lần đầu (UTC)" }, { "LastEventAtUtc", "Sự kiện gần nhất (UTC)" }, { "LastEventActor", "Người thao tác gần nhất" },
            { "LastEventAction", "Thao tác gần nhất" }, { "LatestAtUtc", "Mới nhất lúc (UTC)" }, { "LastIssuedAtUtc", "Xuất gần nhất (UTC)" },
            { "CheckedAt", "Kiểm tra lúc" }, { "OrderDate", "Ngày đặt hàng" }, { "ImportDate", "Ngày nhập" }, { "IssueDate", "Ngày xuất" },
            { "PlanDate", "Ngày kế hoạch" }, { "DeliveryDate", "Ngày giao" }, { "ExpectedDeliveryDate", "Ngày giao dự kiến" },
            { "NextDeliveryDate", "Ngày giao kế tiếp" }, { "NeedByDate", "Ngày cần" }, { "ProductionDate", "Ngày sản xuất" },
            { "TransactionDate", "Ngày giao dịch" }, { "PlannedStart", "Bắt đầu dự kiến" }, { "PlannedEnd", "Kết thúc dự kiến" },
            { "PlannedEndDate", "Ngày kết thúc dự kiến" }, { "StartTime", "Giờ bắt đầu" }, { "EndTime", "Giờ kết thúc" },
            { "EffectiveFrom", "Hiệu lực từ" }, { "EffectiveTo", "Hiệu lực đến" }, { "DueAt", "Hạn lúc" }, { "WaitingAt", "Chờ từ" },
            { "DelayDays", "Số ngày trễ" }, { "ShiftName", "Ca" }, { "ShiftCode", "Mã ca" },
            // Vị trí / kho / sản xuất
            { "WarehouseName", "Tên kho" }, { "WarehouseCode", "Mã kho" }, { "IfsWarehouseCode", "Mã kho IFS" }, { "WhName", "Tên kho" },
            { "RackName", "Tên kệ" }, { "SlotNumber", "Số slot" }, { "SlotDisplay", "Slot" }, { "FromSlotId", "Slot nguồn" },
            { "FromSlotDisplay", "Slot nguồn" }, { "DestinationSlotId", "Slot đích" }, { "DestinationText", "Điểm đến" },
            { "FromLocationNo", "Vị trí nguồn" }, { "ToLocationNo", "Vị trí đích" }, { "IfsLocationNo", "Vị trí IFS" },
            { "FgLocationNo", "Vị trí kho TP" }, { "ProductionLineCode", "Chuyền sản xuất" }, { "LineCode", "Mã chuyền" },
            { "LineName", "Tên chuyền" }, { "DepartmentCode", "Bộ phận" }, { "DepartmentLine", "Bộ phận / chuyền" },
            { "WorkCenterNo", "Work Center" }, { "GearCode", "Mã bánh răng" }, { "GearName", "Tên bánh răng" },
            // Vòng đời Handling Unit (HU) và truy xuất tem linh kiện
            { "HuRole", "Vai trò HU" }, { "SupplierOriginalQr", "QR gốc nhà cung cấp" },
            { "SupplierOriginalQrCount", "Số QR gốc" }, { "SupplierOriginalQrList", "Danh sách QR gốc" },
            { "ParentQr", "QR HU cha" }, { "RelatedQrPayload", "QR liên quan" },
            { "StateChangedAtUtc", "Thời điểm đổi trạng thái" }, { "LastPrintPurpose", "Mục đích in gần nhất" },
            { "LastPrintStatus", "Kết quả in gần nhất" }, { "ReprintReason", "Lý do in lại" },
            { "PreviousLabelDisposition", "Xử lý tem trước" }, { "LastPrintRequestedAtUtc", "Yêu cầu in gần nhất" },
            { "LastReceiptSplitMode", "Kiểu nhận gần nhất" }, { "LastReceiptQty", "SL nhận gần nhất" },
            { "LastReceiptRemainingAfterQty", "SL còn lại HU nguồn" }, { "TargetSlotId", "Mã vị trí nhận" },
            { "LocationDisplay", "Vị trí kho" }, { "EventAtUtc", "Thời điểm sự kiện" },
            { "LifecycleEventId", "Mã sự kiện vòng đời" }, { "OccurredAtUtc", "Thời điểm sự kiện (UTC)" },
            { "EventType", "Loại sự kiện" }, { "FromState", "Trạng thái trước" }, { "ToState", "Trạng thái sau" },
            { "QuantityBefore", "SL trước thao tác" }, { "QuantityAfter", "SL sau thao tác" },
            { "DocumentNo", "Số chứng từ" }, { "ActorCode", "Người thao tác" },
            { "PrinterName", "Tên máy in" }, { "WorkstationName", "Máy trạm" },
            { "LastPrintRequestedBy", "Người yêu cầu in" }, { "LastPrintRequestedAt", "Thời điểm yêu cầu in" },
            { "ReceiptSplitMode", "Kiểu nhận hàng" }, { "InventoryTransactionId", "Mã giao dịch kho" },
            { "StateChangedBy", "Người đổi trạng thái" },
            // Tem / thùng / QR
            { "ContainerCode", "Mã thùng" }, { "QrPayload", "Nội dung QR" }, { "QrData", "Dữ liệu QR" }, { "CartonQr", "QR thùng" },
            { "CombineQr", "QR ghép" }, { "CombineNo", "Số ghép" }, { "LabelCode", "Mã tem" }, { "TemCode", "Mã tem" },
            { "LabelMode", "Chế độ tem" }, { "LabelProfile", "Cấu hình tem" }, { "HandlingUnitType", "Loại thùng" },
            { "HandlingUnitQrPayload", "Nội dung QR thùng" }, { "LotQrPayload", "Nội dung QR lot" }, { "LotType", "Loại lot" },
            { "LotChain", "Chuỗi lot" }, { "PalletSeq", "Số thứ tự pallet" }, { "PalletLabelQty", "SL tem pallet" },
            { "PalletCount", "Số pallet" }, { "PlannedHuQr", "QR thùng dự kiến" }, { "ReceivedHuQr", "QR thùng đã nhận" },
            { "PlannedContainerCode", "Mã thùng dự kiến" }, { "PlannedHuStatus", "Trạng thái thùng dự kiến" },
            { "SealedAtUtc", "Niêm phong lúc (UTC)" }, { "CartonRemainingQty", "SL còn lại trong thùng" },
            // Chung
            { "Seq", "STT" }, { "SeqText", "STT" }, { "SequenceNo", "STT" }, { "LineSeq", "STT" }, { "RowNo", "STT" }, { "QueueSeq", "STT hàng đợi" },
            { "Name", "Tên" }, { "DisplayName", "Tên hiển thị" }, { "Code", "Mã" }, { "Key", "Khóa" }, { "ConfigKey", "Khóa cấu hình" },
            { "TypeText", "Loại" }, { "AreaText", "Khu vực" }, { "SiteText", "Site" }, { "ScopeText", "Phạm vi" }, { "Delivery", "Giao hàng" },
            { "Capacity", "Sức chứa" }, { "ProgressPct", "Tiến độ (%)" }, { "PctReceived", "% đã nhận" }, { "ReceiverName", "Người nhận" },
            { "AttemptCount", "Số lần thử" }, { "AgeText", "Thời gian tồn tại" }, { "EntityName", "Đối tượng" }, { "EventKey", "Mã sự kiện" },
            { "AccessMode", "Quyền truy cập" }, { "OperationCount", "Số công đoạn" }, { "PrintCount", "Số lần in" },
            { "PlanQty", "SL kế hoạch" }, { "PlanLineCount", "Số dòng kế hoạch" }, { "PlanDifferenceQty", "SL chênh lệch kế hoạch" },
            // Ghép / tách thùng thành phẩm (DataGridView và DevExpress dùng chung từ điển)
            { "Qr", "QR thùng" }, { "Part", "Mã hàng" }, { "Lot", "Số lot" },
            { "Count", "SL thực đếm" }, { "Take", "SL lấy" },
            { "ScannedQty", "SL đã quét" }, { "TargetQty", "SL ghép" }, { "PackQty", "Quy cách đóng gói" },
            { "EffectiveQty", "SL hiệu lực" }, { "LotCount", "Số lot" }, { "OriginalQty", "SL tem gốc" },
            { "Part1Qty", "SL tem 1" }, { "Part2Qty", "SL tem 2" }, { "Part3Qty", "SL tem 3" },
            { "FgLotCombineId", "Mã ghép lot" }, { "CreatedAtVn", "Ngày lập" }, { "IssueWarning", "Cảnh báo FIFO" }
        };

        public static GridView Attach(GridView view)
        {
            if (view == null) return null;
            // GridColumnCollection.CollectionChanged là protected (DevExpress 25.2) nên dùng các sự kiện public của GridControl.
            var grid = view.GridControl;
            if (grid != null)
            {
                grid.DataSourceChanged += (s, e) => Apply(view);
                grid.HandleCreated += (s, e) => Apply(view);
            }
            Apply(view);
            return view;
        }

        /// <summary>Gắn bộ Việt hóa tập trung cho ListView; cột dùng ColumnHeader.Name làm khóa từ điển.</summary>
        public static ListView Attach(ListView list)
        {
            if (list == null) return null;
            Apply(list);
            return list;
        }

        /// <summary>Áp dụng caption tập trung cho các cột ListView còn mang tên field mặc định.</summary>
        public static void Apply(ListView list)
        {
            if (list == null) return;
            foreach (ColumnHeader column in list.Columns)
            {
                string field = string.IsNullOrWhiteSpace(column.Name) ? column.Text : column.Name;
                string vi;
                if (string.IsNullOrWhiteSpace(field) || !Captions.TryGetValue(field, out vi)) continue;
                if (!string.IsNullOrWhiteSpace(column.Text) && Normalize(column.Text) != Normalize(field)) continue;
                column.Text = vi;
            }
        }

        /// <summary>Gắn bộ Việt hóa tập trung cho DataGridView; không ghi đè tiêu đề do nghiệp vụ chủ động đặt.</summary>
        public static DataGridView Attach(DataGridView grid)
        {
            if (grid == null) return null;
            grid.DataBindingComplete += (s, e) => Apply(grid);
            grid.HandleCreated += (s, e) => Apply(grid);
            Apply(grid);
            return grid;
        }

        /// <summary>Áp dụng từ điển chung cho cột chưa có tiêu đề hoặc còn tiêu đề mặc định.</summary>
        public static void Apply(DataGridView grid)
        {
            if (grid == null) return;
            foreach (DataGridViewColumn column in grid.Columns)
            {
                string field = string.IsNullOrWhiteSpace(column.DataPropertyName) ? column.Name : column.DataPropertyName;
                string vi;
                if (string.IsNullOrWhiteSpace(field) || !Captions.TryGetValue(field, out vi)) continue;
                string current = column.HeaderText ?? string.Empty;
                if (current.Length > 0 && Normalize(current) != Normalize(field)) continue;
                column.HeaderText = vi;
            }
        }

        /// <summary>
        /// Localizes known display values without changing the raw value in the bound
        /// data source. Unknown values pass through unchanged for compatibility/export.
        /// </summary>
        public static string LocalizeValue(string fieldName, object value)
        {
            if (value == null || value == DBNull.Value) return string.Empty;
            string raw = Convert.ToString(value);
            if (string.IsNullOrWhiteSpace(fieldName) || string.IsNullOrEmpty(raw)) return raw;

            if (string.Equals(fieldName, "ConsumptionItem", StringComparison.OrdinalIgnoreCase) &&
                string.Equals(raw, "Consumed", StringComparison.OrdinalIgnoreCase))
                return "Đã tiêu hao";

            if (string.Equals(fieldName, "PhantomConsume", StringComparison.OrdinalIgnoreCase))
            {
                if (string.Equals(raw, "Not Phantom Consume", StringComparison.OrdinalIgnoreCase))
                    return "Không tiêu hao cụm ảo";
                if (string.Equals(raw, "Phantom Consume", StringComparison.OrdinalIgnoreCase))
                    return "Tiêu hao cụm ảo";
            }

            return raw;
        }

        /// <summary>Đặt tiêu đề tiếng Việt cho các cột còn tiêu đề mặc định; an toàn khi gọi nhiều lần.</summary>
        public static void Apply(GridView view)
        {
            if (view == null) return;
            foreach (GridColumn column in view.Columns)
            {
                if (string.IsNullOrEmpty(column.FieldName)) continue;
                string vi;
                if (!Captions.TryGetValue(column.FieldName, out vi)) continue;
                if (!IsDefaultCaption(column) || column.Caption == vi) continue;
                column.Caption = vi;
            }
        }

        // Tiêu đề mặc định của DevExpress = tên field tách theo chữ hoa ("Component Request Id").
        private static bool IsDefaultCaption(GridColumn column)
        {
            string caption = column.Caption;
            if (string.IsNullOrEmpty(caption)) return true;
            return Normalize(caption) == Normalize(column.FieldName);
        }

        private static string Normalize(string text)
        {
            var sb = new StringBuilder(text.Length);
            foreach (char c in text)
                if (char.IsLetterOrDigit(c)) sb.Append(char.ToLowerInvariant(c));
            return sb.ToString();
        }
    }
}
