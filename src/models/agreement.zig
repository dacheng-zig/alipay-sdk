//! 协议类高频接口：周期扣款/代扣签约页面、协议查询。
const Api = @import("../api.zig").Api;

// ---------- alipay.user.agreement.page.sign（页面签约；pageExecute） ----------

pub const PageSignBiz = struct {
    personal_product_code: []const u8 = "CYCLE_PAY_AUTH_P",
    sign_scene: []const u8 = "INDUSTRY|DEFAULT",
    external_agreement_no: []const u8,
    external_logon_id: ?[]const u8 = null,
    access_params: AccessParams,
    period_rule_params: ?PeriodRuleParams = null,
};

pub const AccessParams = struct {
    channel: []const u8 = "ALIPAYAPP",
};

pub const PeriodRuleParams = struct {
    period_type: []const u8, // DAY / MONTH
    period: []const u8,
    execute_time: []const u8, // yyyy-MM-dd
    single_amount: []const u8,
    total_amount: ?[]const u8 = null,
    total_payments: ?[]const u8 = null,
};

pub const PageSignResp = struct {};

/// 周期扣款/代扣页面签约。用 `.page` 取 HTML 表单。
pub const PageSign = Api("alipay.user.agreement.page.sign", PageSignBiz, PageSignResp);

// ---------- alipay.user.agreement.query（协议查询） ----------

pub const QueryBiz = struct {
    personal_product_code: []const u8 = "CYCLE_PAY_AUTH_P",
    sign_scene: ?[]const u8 = null,
    external_agreement_no: ?[]const u8 = null,
    agreement_no: ?[]const u8 = null,
};

pub const QueryResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    agreement_no: ?[]const u8 = null,
    external_agreement_no: ?[]const u8 = null,
    status: ?[]const u8 = null, // NORMAL / STOP / TEMP
    sign_time: ?[]const u8 = null,
    valid_time: ?[]const u8 = null,
};

/// 协议查询。external_agreement_no 与 agreement_no 二选一。用 `.call`。
pub const Query = Api("alipay.user.agreement.query", QueryBiz, QueryResp);
