package com.donglouqiaoque.dlqqmcpserver.mcp;

import java.util.Set;

/**
 * 工具目录状态：源码屏蔽工具清单。
 *
 * <p>这些工具在 {@code AITools} 中按源码屏蔽方式保留注册代码（注册调用被注释），
 * 因此不会出现在运行时工具列表中，但仍需要在工具管理选项卡中展示并允许配置其风险等级。</p>
 */
public final class ToolCatalog {

    /** 当前源码屏蔽、不注册到运行时的工具。 */
    public static final Set<String> SOURCE_MASKED = Set.of(
            // 工具状态设置（源码屏蔽，但代码逻辑已完整实现）
            "dlqq_mcp_set_tool_state",
            // 动态工具管理（仅保留 dlqq_mcp_refresh_tools）
            "dlqq_mcp_reset_tools",
            "dlqq_mcp_run_tools");

    private ToolCatalog() {
    }

    /** 工具是否为源码屏蔽状态。 */
    public static boolean isSourceMasked(String name) {
        return name != null && SOURCE_MASKED.contains(name);
    }
}
