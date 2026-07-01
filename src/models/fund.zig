//! 资金类高频接口：转账、转账查询、单笔转账页面、账户查询、记账本。
const Api = @import("../api.zig").Api;

// ---------- alipay.fund.trans.uni.transfer（单笔转账） ----------

pub const PayeeInfo = struct {
    identity: []const u8, // 支付宝登录号 / userId
    identity_type: []const u8, // ALIPAY_LOGON_ID / ALIPAY_USER_ID
    name: ?[]const u8 = null,
};

pub const UniTransferBiz = struct {
    out_biz_no: []const u8,
    trans_amount: []const u8, // 元，两位小数字符串
    product_code: []const u8 = "TRANS_ACCOUNT_TRANSFER",
    biz_scene: []const u8 = "DIRECT_TRANSFER",
    order_title: ?[]const u8 = null,
    payee_info: PayeeInfo,
    remark: ?[]const u8 = null,
};

pub const UniTransferResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    out_biz_no: ?[]const u8 = null,
    order_id: ?[]const u8 = null,
    pay_fund_order_id: ?[]const u8 = null,
    status: ?[]const u8 = null, // SUCCESS / FAIL / DEALING / REFUND
    trans_date: ?[]const u8 = null,
};

/// 单笔转账。payee_info 指定收款方。用 `.call`。
pub const UniTransfer = Api("alipay.fund.trans.uni.transfer", UniTransferBiz, UniTransferResp);

// ---------- alipay.fund.trans.common.query（转账业务单据查询） ----------

pub const CommonQueryBiz = struct {
    product_code: []const u8 = "TRANS_ACCOUNT_TRANSFER",
    biz_scene: []const u8 = "DIRECT_TRANSFER",
    out_biz_no: ?[]const u8 = null,
    order_id: ?[]const u8 = null,
    pay_fund_order_id: ?[]const u8 = null,
};

pub const CommonQueryResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    order_id: ?[]const u8 = null,
    pay_fund_order_id: ?[]const u8 = null,
    out_biz_no: ?[]const u8 = null,
    trans_amount: ?[]const u8 = null,
    status: ?[]const u8 = null,
    pay_date: ?[]const u8 = null,
};

/// 转账单据查询。out_biz_no / order_id / pay_fund_order_id 任一定位。用 `.call`。
pub const CommonQuery = Api("alipay.fund.trans.common.query", CommonQueryBiz, CommonQueryResp);

// ---------- alipay.fund.trans.page.pay（页面转账；pageExecute） ----------

pub const PagePayBiz = struct {
    out_biz_no: []const u8,
    trans_amount: []const u8,
    product_code: []const u8 = "STD_RED_PACKET",
    biz_scene: []const u8 = "PERSONAL_PAY",
    order_title: []const u8,
};

pub const PagePayResp = struct {};

/// 页面转账（如红包）。用 `.page` 取 HTML 表单。
pub const PagePay = Api("alipay.fund.trans.page.pay", PagePayBiz, PagePayResp);

// ---------- alipay.fund.account.query（账户余额查询） ----------

pub const AccountQueryBiz = struct {
    alipay_user_id: ?[]const u8 = null,
    account_type: []const u8 = "ACCTRANS_ACCOUNT",
};

pub const AccountQueryResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    available_amount: ?[]const u8 = null,
    freeze_amount: ?[]const u8 = null,
};

/// 账户余额查询。用 `.call`。
pub const AccountQuery = Api("alipay.fund.account.query", AccountQueryBiz, AccountQueryResp);

// ---------- alipay.fund.accountbook.create（记账本创建） ----------

pub const AccountbookCreateBiz = struct {
    out_biz_no: []const u8,
    accountbook_name: []const u8,
    biz_scene: ?[]const u8 = null,
};

pub const AccountbookCreateResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    accountbook_id: ?[]const u8 = null,
};

/// 记账本创建。用 `.call`。
pub const AccountbookCreate = Api("alipay.fund.accountbook.create", AccountbookCreateBiz, AccountbookCreateResp);

// ---------- alipay.fund.accountbook.query（记账本查询） ----------

pub const AccountbookQueryBiz = struct {
    accountbook_id: ?[]const u8 = null,
    out_biz_no: ?[]const u8 = null,
};

pub const AccountbookQueryResp = struct {
    code: []const u8,
    msg: []const u8,
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
    accountbook_id: ?[]const u8 = null,
    accountbook_name: ?[]const u8 = null,
    available_amount: ?[]const u8 = null,
};

/// 记账本查询。accountbook_id 与 out_biz_no 二选一。用 `.call`。
pub const AccountbookQuery = Api("alipay.fund.accountbook.query", AccountbookQueryBiz, AccountbookQueryResp);
