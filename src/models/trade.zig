//! 交易类高频接口：alipay.trade.{pay,query,refund,close,page.pay}。
const Api = @import("../api.zig").Api;

// ---------- alipay.trade.pay（当面付/条码支付） ----------

pub const PayBiz = struct {
    out_trade_no: []const u8,
    scene: []const u8, // bar_code / wave_code
    auth_code: []const u8,
    subject: []const u8,
    total_amount: []const u8,
    store_id: ?[]const u8 = null,
    operator_id: ?[]const u8 = null,
    timeout_express: ?[]const u8 = null,
};

pub const PayResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
    out_trade_no: ?[]const u8 = null,
    total_amount: ?[]const u8 = null,
    gmt_payment: ?[]const u8 = null,
    buyer_pay_amount: ?[]const u8 = null,
};

/// 当面付/条码支付。用 `.call`。
pub const Pay = Api("alipay.trade.pay", PayBiz, PayResp);

// ---------- alipay.trade.query ----------

pub const QueryBiz = struct {
    out_trade_no: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
};

pub const QueryResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
    out_trade_no: ?[]const u8 = null,
    trade_status: ?[]const u8 = null, // WAIT_BUYER_PAY / TRADE_SUCCESS / TRADE_CLOSED / TRADE_FINISHED
    total_amount: ?[]const u8 = null,
    buyer_logon_id: ?[]const u8 = null,
};

/// 交易查询。out_trade_no 与 trade_no 二选一。用 `.call`。
pub const Query = Api("alipay.trade.query", QueryBiz, QueryResp);

// ---------- alipay.trade.refund ----------

pub const RefundBiz = struct {
    refund_amount: []const u8,
    out_trade_no: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
    out_request_no: ?[]const u8 = null,
    refund_reason: ?[]const u8 = null,
};

pub const RefundResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
    out_trade_no: ?[]const u8 = null,
    refund_fee: ?[]const u8 = null,
    gmt_refund_pay: ?[]const u8 = null,
};

/// 交易退款。out_trade_no 与 trade_no 二选一；out_request_no 标识部分退款。用 `.call`。
pub const Refund = Api("alipay.trade.refund", RefundBiz, RefundResp);

// ---------- alipay.trade.close ----------

pub const CloseBiz = struct {
    out_trade_no: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
    operator_id: ?[]const u8 = null,
};

pub const CloseResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    trade_no: ?[]const u8 = null,
    out_trade_no: ?[]const u8 = null,
};

/// 交易关闭。out_trade_no 与 trade_no 二选一。用 `.call`。
pub const Close = Api("alipay.trade.close", CloseBiz, CloseResp);

// ---------- alipay.trade.page.pay（电脑网站支付；用 pageExecute 返回 HTML） ----------

pub const PagePayBiz = struct {
    out_trade_no: []const u8,
    total_amount: []const u8,
    subject: []const u8,
    product_code: []const u8 = "FAST_INSTANT_TRADE_PAY",
    body: ?[]const u8 = null,
    time_expire: ?[]const u8 = null,
};

/// page.pay 走 pageExecute 返回 HTML，无 JSON 响应；此 Resp 仅占位。
pub const PagePayResp = struct {};

/// 电脑网站支付。用 `.page` 取自动提交的 HTML 表单（非 .call）。
pub const PagePay = Api("alipay.trade.page.pay", PagePayBiz, PagePayResp);
