//! WMI 错误分类（供 LHM/OHM 与 ACPI 后端共享，仅在相关 feature 开启时编译）。

use wmi::WMIError;

/// WMI 失败语义分类。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum WmiErrorKind {
    /// 命名空间不存在：监控软件未运行、未安装，或 ACPI WMI 不可用。
    NamespaceMissing,
    /// 命名空间存在但目标 WMI 类不存在（例如 `Sensor` 类或 ACPI 热区类缺失）。
    ClassMissing,
    /// 访问被拒绝（权限不足）。
    AccessDenied,
    /// 其他 WMI/COM/反序列化错误。
    Other(String),
}

pub(crate) fn classify_wmi_error(error: WMIError) -> WmiErrorKind {
    match error {
        WMIError::HResultError { hres } => classify_hresult(hres),
        other => WmiErrorKind::Other(other.to_string()),
    }
}

/// 按常见 WBEM HRESULT 分类：
/// - `0x80041002`（WBEM_E_NOT_FOUND）/ `0x8004100E`（WBEM_E_INVALID_NAMESPACE）
/// - `0x80041010`（WBEM_E_INVALID_CLASS）
/// - `0x80041003`（WBEM_E_ACCESS_DENIED）
pub(crate) fn classify_hresult(hres: i32) -> WmiErrorKind {
    match hres as u32 {
        0x8004_1002 | 0x8004_100E => WmiErrorKind::NamespaceMissing,
        0x8004_1010 => WmiErrorKind::ClassMissing,
        0x8004_1003 => WmiErrorKind::AccessDenied,
        _ => WmiErrorKind::Other(format!("WMI HRESULT 0x{:08X}", hres as u32)),
    }
}

pub(crate) fn kind_detail(kind: &WmiErrorKind) -> String {
    match kind {
        WmiErrorKind::NamespaceMissing => "命名空间不存在".to_owned(),
        WmiErrorKind::ClassMissing => "命名空间存在但 WMI 类不存在".to_owned(),
        WmiErrorKind::AccessDenied => "WMI 访问被拒绝（权限不足）".to_owned(),
        WmiErrorKind::Other(detail) => detail.clone(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_missing_namespace_class_and_access_denied() {
        assert_eq!(
            classify_hresult(0x8004_100E_u32 as i32),
            WmiErrorKind::NamespaceMissing
        );
        assert_eq!(
            classify_hresult(0x8004_1002_u32 as i32),
            WmiErrorKind::NamespaceMissing
        );
        assert_eq!(
            classify_hresult(0x8004_1010_u32 as i32),
            WmiErrorKind::ClassMissing
        );
        assert_eq!(
            classify_hresult(0x8004_1003_u32 as i32),
            WmiErrorKind::AccessDenied
        );
        match classify_hresult(0x8004_1001_u32 as i32) {
            WmiErrorKind::Other(detail) => assert!(detail.contains("0x80041001")),
            other => panic!("期望 Other，实际 {other:?}"),
        }
    }

    #[test]
    fn detail_messages_are_explicit() {
        assert!(kind_detail(&WmiErrorKind::NamespaceMissing).contains("不存在"));
        assert!(kind_detail(&WmiErrorKind::ClassMissing).contains("类不存在"));
        assert!(kind_detail(&WmiErrorKind::AccessDenied).contains("权限不足"));
        assert_eq!(kind_detail(&WmiErrorKind::Other("boom".to_owned())), "boom");
    }
}
