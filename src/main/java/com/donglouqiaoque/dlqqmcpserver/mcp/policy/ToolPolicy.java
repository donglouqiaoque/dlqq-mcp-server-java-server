package com.donglouqiaoque.dlqqmcpserver.mcp.policy;

import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.ToolResultException;
import com.donglouqiaoque.dlqqmcpserver.mcp.tools.FileTools;
import com.donglouqiaoque.dlqqmcpserver.utils.RuntimeDirs;
import com.donglouqiaoque.dlqqmcpserver.utils.SessionScope;
import com.donglouqiaoque.dlqqmcpserver.utils.Workspace;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 工具权限策略。
 *
 * <p>依据内置风险表（resources/tool_policy.txt，来自《MCP 工具风险与隐藏状态清单》）
 * 与 AI 权限等级设置，在每次 tools/call 前判定：允许 / 需要用户批准 / 直接拒绝。</p>
 *
 * <p>设置项（工作区 .dlqq/settings/settings.properties）：</p>
 * <ul>
 *   <li>{@code permission.resource.level}：对话模式 / 只读 / workspace / approval（默认） /
 *       highrisk / full / custom</li>
 *   <li>{@code permission.peripheral.level}：对话模式 / 只读 / approval（默认） / highrisk /
 *       full / custom</li>
 *   <li>{@code tool.policy.<工具名>=allow|approve|deny}：自定义权限时逐工具覆盖</li>
 * </ul>
 */
public final class ToolPolicy {

    public enum Risk { SAFE, RISK, HIGH }

    /**
     * 工具可见程度（与 README 的四种隐藏状态一致）。
     *
     * <ul>
     *   <li>{@code FULL}：完全访问，tools/list 可见且可调用；</li>
     *   <li>{@code VIEW_ONLY}：仅可查看，tools/list 可见但调用被拒绝；</li>
     *   <li>{@code HIDDEN}：已被隐藏，tools/list 不返回且调用被拒绝；</li>
     *   <li>{@code SOURCE_MASKED}：源码屏蔽，不注册，只有修改源码才能调用。</li>
     * </ul>
     */
    public enum Visibility {
        FULL, VIEW_ONLY, HIDDEN, SOURCE_MASKED;

        /** 是否出现在 tools/list 中。 */
        public boolean listed() {
            return this == FULL || this == VIEW_ONLY;
        }

        /** 是否允许调用。 */
        public boolean callable() {
            return this == FULL;
        }
    }

    public enum Decision { ALLOW, APPROVE, DENY, ERROR }

    private static final String RESOURCE_LEVEL_KEY = "permission.resource.level";
    private static final String OPERATION_LEVEL_KEY = "permission.operation.level";
    private static final String LEGACY_OPERATION_LEVEL_KEY = "permission.peripheral.level";
    private static final String CUSTOM_PREFIX = "tool.policy.";
    /** .dlqq 目录拒绝消息（读与写都拒绝，cache 会话目录除外）。 */
    private static final String DLQQ_DENY_MESSAGE =
            "禁止访问 .dlqq 目录（配置/日志/缓存/数据由服务端管理，任何权限等级均不可读写；仅当前会话缓存目录内容除外）";
    /** 服务端内部执行的例外工具：不受 .dlqq 文件访问规则限制。 */
    private static final Set<String> MANAGEMENT_TOOLS = Set.of(
            "dlqq_clear_mcp_cache",
            "dlqq_clear_mcp_log",
            "dlqq_clear_mcp_data",
            "dlqq_get_mcp_properties",
            "dlqq_set_mcp_properties",
            "dlqq_reset_mcp_properties",
            "dlqq_mcp_set_tool_state",
            "dlqq_workspace_set",
            "dlqq_workspace_get",
            "dlqq_workspace_reset",
            "dlqq_workspace_permission_set",
            "dlqq_get_mcp_version",
            "dlqq_get_cwd_path",
            "dlqq_get_tool_list",
            "dlqq_get_tools_env",
            "dlqq_clear_command_list",
            "dlqq_clear_powershell_list",
            "dlqq_clear_pwsh_list");

    /**
     * 构建/烧录类脚本工具：耗时不可控（编译、擦除、下载固件可能远超 50 秒），
     * 默认总超时放宽到 {@link #BUILD_TOOL_TIMEOUT_SECONDS}（300 秒）。
     */
    private static final Set<String> BUILD_TOOLS = Set.of(
            "dlqq_build_project",
            "dlqq_rebuild_project",
            "dlqq_chip_erase",
            "dlqq_chip_download",
            "dlqq_erase_download",
            "dlqq_build_erase_download",
            "dlqq_rebuild_erase_download");

    /**
     * 运行/调试类脚本工具：脚本通常常驻（启动服务、挂调试器），
     * 默认以 {@code no_wait=true} 后台方式执行，立即返回、不设总超时。
     */
    private static final Set<String> BACKGROUND_DEFAULT_TOOLS = Set.of(
            "dlqq_run_project",
            "dlqq_debug_project",
            "dlqq_build_run_project",
            "dlqq_build_debug_project",
            "dlqq_rebuild_run_project",
            "dlqq_rebuild_debug_project");

    /**
     * 对话模式（资源权限 chat）下唯一允许调用的工具：联网搜索与网页抓取。
     *
     * <p>其余工具——包括搜索、读取文件等资源风险为「无危」的工具——一律拒绝。
     * 那些工具的资源风险是 SAFE，会在权限判断处被短路放行，因此 {@link #decide}
     * 必须在本集合之外、任何风险判断之前完成拦截。</p>
     */
    private static final Set<String> CHAT_MODE_ALLOWED_TOOLS = Set.of(
            "dlqq_deepseek_web_search",
            "dlqq_deepseek_web_fetch");

    /** 构建/烧录类工具的默认总超时（秒）。 */
    public static final int BUILD_TOOL_TIMEOUT_SECONDS = 300;

    private static final Map<String, Risk[]> RISKS = new HashMap<>();
    private static final Map<String, Visibility> VISIBILITY = new HashMap<>();

    /** 每个工作区 settings 目录下的工具策略覆盖文件名（与 settings.properties 同级）。 */
    public static final String POLICY_FILE_NAME = "tool_policy.txt";

    /** 工作区覆盖策略缓存：文件变化（mtime/size）后自动重新读取。 */
    private static final Map<String, CachedPolicy> POLICY_CACHE = new ConcurrentHashMap<>();

    /** 单个工具的有效策略。 */
    public record PolicyEntry(Risk resourceRisk, Risk peripheralRisk, Visibility visibility) {

        /** 兼容旧布尔构造：true=已被隐藏，false=完全访问。 */
        public PolicyEntry(Risk resourceRisk, Risk peripheralRisk, boolean hidden) {
            this(resourceRisk, peripheralRisk, hidden ? Visibility.HIDDEN : Visibility.FULL);
        }

        public boolean hidden() {
            return visibility == Visibility.HIDDEN || visibility == Visibility.SOURCE_MASKED;
        }
    }

    private record CachedPolicy(long modifiedMillis, long size, Map<String, PolicyEntry> entries) {
    }

    static {
        loadResource();
    }

    private ToolPolicy() {
    }

    /** 判定一次工具调用。 */
    public static Result decide(String toolName, Map<String, Object> arguments) {
        // 权限/工作区管理工具：任意权限等级下都可调用；
        // 降权直接执行、提权由工具自身弹带倒计时的审批窗口（与提权工具逻辑一致）
        if ("dlqq_workspace_permission_set".equals(toolName)
                || "dlqq_workspace_set".equals(toolName)
                || "dlqq_workspace_reset".equals(toolName)) {
            return Result.allow();
        }

        // 对话模式：只放行联网工具，其余一律拒绝。
        // 必须放在下面的 SAFE 短路之前——读取、搜索等无危工具的资源风险是 SAFE，
        // 会在权限判断处被直接放行，拦截若不前置就形同虚设。
        if ("chat".equals(resourceLevel())) {
            if (CHAT_MODE_ALLOWED_TOOLS.contains(toolName)) {
                return Result.allow();
            }
            return Result.deny("当前为对话模式：仅允许联网搜索工具"
                    + "（dlqq_deepseek_web_search / dlqq_deepseek_web_fetch），其它工具一律禁止调用");
        }

        String custom = setting(CUSTOM_PREFIX + toolName);
        if (custom != null) {
            String value = custom.trim().toLowerCase();
            if ("allow".equals(value)) {
                return Result.allow();
            }
            if ("deny".equals(value)) {
                return Result.deny("自定义权限禁止执行该工具（tool.policy." + toolName + "=deny）");
            }
            if ("approve".equals(value)) {
                return Result.approve("自定义权限要求用户批准后执行该工具");
            }
        }
        PolicyEntry effectivePolicy = policyFor(toolName);
        Risk[] risk = new Risk[] {effectivePolicy.resourceRisk(), effectivePolicy.peripheralRisk()};
        // .dlqq 目录（配置/缓存/数据）对 AI 封闭；仅当前会话缓存目录内容可读写，log 目录仅白名单工具可读
        if (!MANAGEMENT_TOOLS.contains(toolName)) {
            Result dlqq = decideDlqqAccess(toolName, arguments);
            if (dlqq != null) {
                return dlqq;
            }
        }

        // dlqq_overwrite_file：审批前评估覆盖幅度——
        // 文件不存在直接报错（提示 create_file）；小文件且相似度 >= 90% 时降级为风险工具；
        // 文件过大/无法读取/相似度不足时保持高危。
        if ("dlqq_overwrite_file".equals(toolName)) {
            OverwriteRiskAssessor.Result assessment = OverwriteRiskAssessor.assess(arguments);
            if (assessment.decision() == OverwriteRiskAssessor.Decision.ERROR) {
                return Result.error(assessment.message());
            }
            if (assessment.decision() == OverwriteRiskAssessor.Decision.DOWNGRADE) {
                risk[0] = Risk.RISK;
            }
        }

        // dlqq_replace_text_in_dir：审批前做只读预检——
        // 「是否先搜索过」「扩展名是否超范围」都是纯内存判断，
        // 提前失败可避免用户批准一个注定失败的写操作。
        if ("dlqq_replace_text_in_dir".equals(toolName)) {
            try {
                FileTools.precheckReplaceTextInDir(arguments);
            } catch (ToolResultException e) {
                return Result.error(e.getMessage());
            }
        }

        // 通用属性工具禁止修改/重置权限、脚本、工具管理等受保护属性：直接拒绝，不进入审批。
        if ("dlqq_set_mcp_properties".equals(toolName)) {
            Object key = arguments == null ? null : arguments.get("key");
            Object value = arguments == null ? null : arguments.get("value");
            String text = key instanceof String valueText ? valueText : "";
            String newValue = value instanceof String text2 ? text2 : "";
            if (text.isBlank() || newValue.isEmpty()) {
                return Result.error("必须同时指定 key 和 value；查询属性请使用 dlqq_get_mcp_properties");
            }
            if (isProtectedPropertyKey(text)) {
                return Result.error("拒绝修改：" + text
                        + " 属于权限/脚本/工具管理保护属性，不能通过 dlqq_set_mcp_properties 修改");
            }
        }
        if ("dlqq_reset_mcp_properties".equals(toolName)) {
            Object key = arguments == null ? null : arguments.get("key");
            Object keys = arguments == null ? null : arguments.get("keys");
            String text = key instanceof String valueText ? valueText : "";
            boolean hasKey = !text.isBlank();
            boolean hasKeys = keys instanceof List<?> list && !list.isEmpty();
            if (hasKey && hasKeys) {
                return Result.error("不能同时指定 key 和 keys，请二选一");
            }
            if (hasKey && isProtectedPropertyKey(text)) {
                return Result.error("拒绝重置：" + text
                        + " 属于权限/脚本/工具管理保护属性");
            }
        }

        boolean inside = isInsideWorkspace(arguments);

        // 只在工具确实使用对应能力时才判断该维度权限：
        // 无资源读写（资源风险 SAFE）不判资源权限；无外设操作（操作风险 SAFE）不判操作权限；
        // 两者都使用的工具（如截图）才两个维度都判断。
        Result resource = risk[0] == Risk.SAFE ? Result.allow() : decideResource(risk[0], inside);
        Result operation = risk[1] == Risk.SAFE ? Result.allow() : decideOperation(risk[1]);
        if (resource.decision == Decision.DENY) {
            return resource;
        }
        if (operation.decision == Decision.DENY) {
            return operation;
        }
        if (resource.decision == Decision.APPROVE) {
            return resource;
        }
        if (operation.decision == Decision.APPROVE) {
            return operation;
        }
        return Result.allow();
    }

    /** 工具是否默认隐藏（内置 tool_policy.txt 的 defaultHidden 状态）。 */
    public static boolean isHiddenByDefault(String toolName) {
        Visibility visibility = VISIBILITY.getOrDefault(toolName, Visibility.FULL);
        return visibility == Visibility.HIDDEN || visibility == Visibility.SOURCE_MASKED;
    }

    /**
     * 当前工作区的有效工具策略：内置默认值 + 工作区 tool_policy.txt 覆盖值。
     *
     * @param toolName 工具名
     * @return 有效策略；未配置的工具按 S/S/完全访问 处理
     */
    public static PolicyEntry policyFor(String toolName) {
        if (toolName == null || toolName.isBlank()) {
            return new PolicyEntry(Risk.SAFE, Risk.SAFE, Visibility.FULL);
        }
        PolicyEntry override = workspaceOverrides().get(toolName);
        return override != null ? override : defaultPolicyFor(toolName);
    }

    /** 当前工作区中该工具是否出现在 tools/list（完全访问或仅可查看）。 */
    public static boolean isVisible(String toolName) {
        return policyFor(toolName).visibility().listed();
    }

    /** 当前工作区中该工具是否允许调用（只有完全访问允许）。 */
    public static boolean isCallable(String toolName) {
        return policyFor(toolName).visibility().callable();
    }

    /** 内置默认策略全集（控制台工具管理页使用）。 */
    public static Map<String, PolicyEntry> defaultPolicy() {
        Map<String, PolicyEntry> entries = new LinkedHashMap<>();
        for (String name : RISKS.keySet()) {
            entries.put(name, defaultPolicyFor(name));
        }
        return entries;
    }

    /** 指定工作区的策略覆盖文件路径：settings/<hash>/tool_policy.txt。 */
    public static Path policyFileFor(Path workspace) {
        if (workspace == null) {
            return null;
        }
        Path settingsFile = Workspace.settingsFileOf(workspace);
        Path directory = settingsFile.getParent();
        return directory == null ? null : directory.resolve(POLICY_FILE_NAME);
    }

    /** 读取指定工作区的策略覆盖项（只包含覆盖文件中的行）。 */
    public static Map<String, PolicyEntry> readPolicyOverrides(Path workspace) {
        return parsePolicyFile(policyFileFor(workspace));
    }

    /** 写入指定工作区的策略覆盖项（只写修改过的工具）。 */
    public static void writePolicyOverrides(Path workspace, Map<String, PolicyEntry> overrides) throws IOException {
        Path file = policyFileFor(workspace);
        if (file == null) {
            throw new IOException("无法确定工作区工具策略文件");
        }
        Path directory = file.getParent();
        if (directory != null) {
            Files.createDirectories(directory);
        }
        Map<String, PolicyEntry> safeOverrides = overrides == null ? Map.of() : overrides;
        List<String> names = new ArrayList<>(safeOverrides.keySet());
        names.sort(String::compareTo);
        try (var writer = Files.newBufferedWriter(file, StandardCharsets.UTF_8)) {
            writer.write("# Tool policy overrides: name|resourceRisk|peripheralRisk|visibility\n");
            writer.write("# risk: S=safe R=risk H=high ; visibility: 0=full, 1=hidden, 2=view-only, 3=source-masked\n");
            for (String name : names) {
                PolicyEntry entry = safeOverrides.get(name);
                if (entry == null) {
                    continue;
                }
                writer.write(name + "|" + riskCode(entry.resourceRisk()) + "|"
                        + riskCode(entry.peripheralRisk()) + "|" + visibilityCode(entry.visibility()) + "\n");
            }
        }
        POLICY_CACHE.remove(file.toString());
    }

    private static PolicyEntry defaultPolicyFor(String toolName) {
        Risk[] risk = RISKS.get(toolName);
        Visibility visibility = VISIBILITY.getOrDefault(toolName, Visibility.FULL);
        if (risk == null) {
            return new PolicyEntry(Risk.SAFE, Risk.SAFE, visibility);
        }
        return new PolicyEntry(risk[0], risk[1], visibility);
    }

    private static Map<String, PolicyEntry> workspaceOverrides() {
        Path file = currentPolicyFile();
        if (file == null) {
            return Map.of();
        }
        String cacheKey = file.toString();
        try {
            if (!Files.isRegularFile(file)) {
                POLICY_CACHE.remove(cacheKey);
                return Map.of();
            }
            long modified = Files.getLastModifiedTime(file).toMillis();
            long size = Files.size(file);
            CachedPolicy cached = POLICY_CACHE.get(cacheKey);
            if (cached != null && cached.modifiedMillis() == modified && cached.size() == size) {
                return cached.entries();
            }
            Map<String, PolicyEntry> entries = parsePolicyFile(file);
            POLICY_CACHE.put(cacheKey, new CachedPolicy(modified, size, entries));
            return entries;
        } catch (IOException | RuntimeException e) {
            return Map.of();
        }
    }

    private static Path currentPolicyFile() {
        try {
            Path settingsFile = Workspace.getSettingsFile();
            Path directory = settingsFile.getParent();
            return directory == null ? null : directory.resolve(POLICY_FILE_NAME);
        } catch (RuntimeException e) {
            return null;
        }
    }

    private static Map<String, PolicyEntry> parsePolicyFile(Path file) {
        Map<String, PolicyEntry> entries = new LinkedHashMap<>();
        if (file == null || !Files.isRegularFile(file)) {
            return entries;
        }
        try (BufferedReader reader = Files.newBufferedReader(file, StandardCharsets.UTF_8)) {
            String line;
            while ((line = reader.readLine()) != null) {
                String text = line.trim();
                if (text.isEmpty() || text.startsWith("#")) {
                    continue;
                }
                String[] parts = text.split("\\|");
                if (parts.length < 4) {
                    continue;
                }
                String name = parts[0].trim();
                if (name.isEmpty()) {
                    continue;
                }
                entries.put(name, new PolicyEntry(parseRisk(parts[1]), parseRisk(parts[2]),
                        parseVisibility(parts[3])));
            }
        } catch (IOException ignored) {
            // 读取失败时按无覆盖处理
        }
        return entries;
    }

    private static String riskCode(Risk risk) {
        if (risk == Risk.HIGH) {
            return "H";
        }
        return risk == Risk.RISK ? "R" : "S";
    }

    private static String visibilityCode(Visibility visibility) {
        if (visibility == Visibility.HIDDEN) {
            return "1";
        }
        if (visibility == Visibility.VIEW_ONLY) {
            return "2";
        }
        if (visibility == Visibility.SOURCE_MASKED) {
            return "3";
        }
        return "0";
    }

    private static Visibility parseVisibility(String text) {
        return switch (text == null ? "" : text.trim()) {
            case "0" -> Visibility.FULL;
            case "2" -> Visibility.VIEW_ONLY;
            case "3" -> Visibility.SOURCE_MASKED;
            default -> Visibility.HIDDEN;
        };
    }

    /**
     * 属性是否属于权限/脚本/工具管理等受保护配置。
     * 这类配置只能通过专用安全工具修改，不允许通过通用属性工具设置或重置。
     */
    public static boolean isProtectedPropertyKey(String key) {
        if (key == null || key.isBlank()) {
            return false;
        }
        return key.startsWith("permission.")
                || key.startsWith("script.")
                || key.startsWith("tool.policy.")
                || key.startsWith("mcp.tools.");
    }

    /** 工具风险摘要（用于审批窗口展示，按当前工作区覆盖值计算）。 */
    public static String riskSummary(String toolName) {
        PolicyEntry entry = policyFor(toolName);
        return "资源风险：" + riskLabel(entry.resourceRisk()) + "；操作风险：" + riskLabel(entry.peripheralRisk());
    }

    /** 参数中的路径是否位于当前工作区内。 */
    public static boolean argumentsInsideWorkspace(Map<String, Object> arguments) {
        return isInsideWorkspace(arguments);
    }

    /** 是否为构建/烧录类脚本工具（默认总超时放宽到 300 秒）。 */
    public static boolean isBuildTool(String toolName) {
        return toolName != null && BUILD_TOOLS.contains(toolName);
    }

    /** 是否为运行/调试类脚本工具（默认以 no_wait 后台方式执行）。 */
    public static boolean isBackgroundDefaultTool(String toolName) {
        return toolName != null && BACKGROUND_DEFAULT_TOOLS.contains(toolName);
    }

    /**
     * 允许只读访问 {@code .dlqq/log} 的工具白名单；其余工具一律禁止访问 log 目录。
     * 日志由服务端写入，AI 只允许读，不允许改。
     */
    private static final Set<String> LOG_READ_TOOLS = Set.of(
            "dlqq_read_file",
            "dlqq_search_text_in_file",
            "dlqq_search_text_in_dir",
            "dlqq_search_file",
            "dlqq_search_dir",
            "dlqq_list_dir_files",
            "dlqq_list_dir_tree",
            "dlqq_read_bin_file");

    /**
     * 判定本次调用涉及的 .dlqq 路径：没有任何 .dlqq 路径时返回 null（继续常规权限判定）；
     * 全部位于当前工作区缓存目录内容内时直接允许；log 目录仅允许白名单工具只读访问；其余情况拒绝。
     */
    private static Result decideDlqqAccess(String toolName, Map<String, Object> arguments) {
        List<Path> touched = new ArrayList<>();
        collectTouchedPaths(arguments, touched);
        boolean anyDlqq = false;
        Path cacheDir = currentCacheDirOrNull();
        Path logRoot = RuntimeDirs.getLogRoot().toAbsolutePath().normalize();
        boolean logReadAllowed = LOG_READ_TOOLS.contains(toolName);
        for (Path path : touched) {
            if (!Workspace.touchesDlqq(path)) {
                continue;
            }
            anyDlqq = true;
            Path normalized = path.toAbsolutePath().normalize();
            // 日志目录：仅只读工具可访问，且不允许指向 log 根节点本身
            if (normalized.startsWith(logRoot)) {
                if (!logReadAllowed) {
                    return Result.deny(DLQQ_DENY_MESSAGE);
                }
                if (normalized.equals(logRoot)) {
                    return Result.deny("禁止访问 log 根目录节点（可指定具体子目录或日志文件）");
                }
                continue;
            }
            if (cacheDir == null) {
                return Result.deny(DLQQ_DENY_MESSAGE);
            }
            if (normalized.equals(cacheDir) || cacheDir.startsWith(normalized)) {
                return Result.deny("禁止修改缓存目录节点（只能读写当前工作区缓存目录内的内容）");
            }
            if (!normalized.startsWith(cacheDir)) {
                return Result.deny(DLQQ_DENY_MESSAGE);
            }
        }
        if (!anyDlqq) {
            return null;
        }
        for (Path path : touched) {
            Path normalized = path.toAbsolutePath().normalize();
            if (normalized.startsWith(logRoot)) {
                // 日志目录只读放行：交由常规权限判定（不视为写入工作区内容）
                return null;
            }
            if (cacheDir == null || !normalized.startsWith(cacheDir)) {
                // 混合路径（如缓存目录内文件移动到工作区）：交由常规权限判定
                return null;
            }
        }
        return Result.allow();
    }

    /** 收集参数中出现的路径（含 dlqq_mcp_run_tools 的嵌套 arguments）。 */
    @SuppressWarnings("unchecked")
    private static void collectTouchedPaths(Map<String, Object> arguments, List<Path> out) {
        if (arguments == null) {
            return;
        }
        Object nested = arguments.get("arguments");
        if (nested instanceof Map<?, ?> nestedMap) {
            collectTouchedPaths((Map<String, Object>) nestedMap, out);
        }
        for (String key : new String[] {"path", "file_path", "dir_path", "search_path",
                "source_path", "target_path", "new_path", "old_path", "output_path", "output_dir"}) {
            Object value = arguments.get(key);
            if (value == null) {
                continue;
            }
            String text = String.valueOf(value).trim();
            if (text.isEmpty()) {
                continue;
            }
            try {
                out.add(Workspace.resolve(text));
            } catch (RuntimeException ignored) {
                // 非法路径交由工具自身校验
            }
        }
    }

    /** 当前工作区缓存目录；未初始化或异常时返回 null（按拒绝处理）。 */
    private static Path currentCacheDirOrNull() {
        try {
            return SessionScope.currentCacheDir().toAbsolutePath().normalize();
        } catch (RuntimeException e) {
            return null;
        }
    }

    private static String riskLabel(Risk risk) {
        if (risk == Risk.HIGH) {
            return "高危";
        }
        if (risk == Risk.RISK) {
            return "风险";
        }
        return "无危";
    }

    private static Result decideResource(Risk risk, boolean inside) {
        String level = resourceLevel();
        if ("custom".equals(level)) {
            return Result.allow();
        }
        if ("chat".equals(level)) {
            return Result.deny("当前为对话模式：禁止任何资源操作");
        }
        if ("full".equals(level)) {
            return Result.allow();
        }
        if (risk == Risk.SAFE) {
            return Result.allow();
        }
        if ("readonly".equals(level)) {
            return Result.deny("资源权限为只读：禁止修改设备资源");
        }
        if (risk == Risk.HIGH) {
            if ("highrisk".equals(level) || "approval".equals(level)) {
                return Result.approve("高危资源工具需要用户批准后执行");
            }
            return Result.deny("当前资源权限等级禁止高危工具（" + level + "）");
        }
        // risk == RISK
        if ("workspace".equals(level)) {
            return inside ? Result.allow() : Result.deny("当前为工作区内修改模式：禁止修改工作区外内容");
        }
        if ("approval".equals(level)) {
            return inside ? Result.allow() : Result.approve("需要用户批准后修改工作区外内容");
        }
        // highrisk：风险级资源工具直接执行，只有高危才弹审批（与操作侧语义一致）
        return Result.allow();
    }

    private static Result decideOperation(Risk risk) {
        String level = operationLevel();
        if ("custom".equals(level)) {
            return Result.allow();
        }
        if ("chat".equals(level)) {
            return Result.deny("当前为对话模式：禁止任何外设操作");
        }
        if ("full".equals(level)) {
            return Result.allow();
        }
        if (risk == Risk.SAFE) {
            return Result.allow();
        }
        if ("readonly".equals(level)) {
            return Result.deny("操作权限为只读：禁止操作设备外设");
        }
        if (risk == Risk.HIGH) {
            return Result.approve("高危外设操作需要用户批准后执行");
        }
        if ("approval".equals(level)) {
            return Result.approve("外设操作需要用户批准后执行");
        }
        // highrisk：风险级外设工具直接执行，只有高危才弹审批（与资源侧语义一致）
        return Result.allow();
    }

    /** 资源权限等级：未配置时回落到新工作区默认值（只读）。 */
    private static String resourceLevel() {
        String level = level(RESOURCE_LEVEL_KEY, null);
        return level == null ? Workspace.DEFAULT_PERMISSION : level;
    }

    /** 操作权限等级（新键优先，历史 peripheral 键兼容）：未配置时回落到只读。 */
    private static String operationLevel() {
        String level = level(OPERATION_LEVEL_KEY, null);
        if (level == null) {
            level = level(LEGACY_OPERATION_LEVEL_KEY, null);
        }
        return level == null ? Workspace.DEFAULT_OPERATION_PERMISSION : level;
    }

    /** 判断参数中的路径是否位于当前工作区内（无路径参数时按工作区内处理）。 */
    private static boolean isInsideWorkspace(Map<String, Object> arguments) {
        if (arguments == null || arguments.isEmpty()) {
            return true;
        }
        Path root = Workspace.getRoot().toAbsolutePath().normalize();
        String rootText = normalizeForCompare(root);
        for (String key : new String[] {"path", "file_path", "dir_path", "search_path",
                "source_path", "target_path", "new_path", "old_path"}) {
            Object value = arguments.get(key);
            if (value == null) {
                continue;
            }
            String text = String.valueOf(value).trim();
            if (text.isEmpty()) {
                continue;
            }
            try {
                Path resolved = Workspace.resolve(text).toAbsolutePath().normalize();
                String resolvedText = normalizeForCompare(resolved);
                // 先做规范化字符串前缀比较（大小写不敏感，Windows 盘符/路径分隔符差异可兼容），
                // 再进行 Path 前缀比较（处理符号链接/8.3 短路径等场景）
                boolean inside = resolvedText.equals(rootText)
                        || resolvedText.startsWith(rootText.endsWith("/") ? rootText : rootText + "/")
                        || resolved.startsWith(root);
                if (!inside) {
                    try {
                        Path realRoot = root.toRealPath();
                        Path realResolved = resolved.toRealPath();
                        if (realResolved.startsWith(realRoot)) {
                            inside = true;
                        }
                    } catch (Exception ignored) {
                        // 文件不存在时保持原判断
                    }
                }
                if (!inside) {
                    return false;
                }
            } catch (Exception ignored) {
                return false;
            }
        }
        return true;
    }

    /** 统一路径比较格式：绝对路径、反斜杠、小写、去尾部分隔符。 */
    private static String normalizeForCompare(Path path) {
        String text = path.toAbsolutePath().normalize().toString().replace('\\', '/').toLowerCase();
        while (text.endsWith("/") && text.length() > 2) {
            text = text.substring(0, text.length() - 1);
        }
        return text;
    }

    private static String level(String key, String fallback) {
        String value = setting(key);
        if (value == null || value.isBlank()) {
            return fallback;
        }
        String text = value.trim().toLowerCase();
        return text.isEmpty() ? fallback : text;
    }

    private static String setting(String key) {
        try {
            return Workspace.getSettingValue(key);
        } catch (Exception e) {
            return null;
        }
    }

    private static void loadResource() {
        try (InputStream in = ToolPolicy.class.getResourceAsStream("/tool_policy.txt")) {
            if (in == null) {
                return;
            }
            try (BufferedReader reader = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) {
                    String text = line.trim();
                    if (text.isEmpty() || text.startsWith("#")) {
                        continue;
                    }
                    String[] parts = text.split("\\|");
                    if (parts.length < 4) {
                        continue;
                    }
                    String name = parts[0].trim();
                    Risk resourceRisk = parseRisk(parts[1]);
                    Risk peripheralRisk = parseRisk(parts[2]);
                    RISKS.put(name, new Risk[] {resourceRisk, peripheralRisk});
                    VISIBILITY.put(name, parseVisibility(parts[3]));
                }
            }
        } catch (Exception ignored) {
            // 策略表加载失败时保持空表，所有工具按安全级放行，不影响服务启动
        }
    }

    private static Risk parseRisk(String text) {
        String value = text.trim().toLowerCase();
        if ("h".equals(value)) {
            return Risk.HIGH;
        }
        if ("r".equals(value)) {
            return Risk.RISK;
        }
        return Risk.SAFE;
    }

    /** 判定结果。 */
    public static final class Result {
        private final Decision decision;
        private final String message;

        private Result(Decision decision, String message) {
            this.decision = decision;
            this.message = message;
        }

        private static Result allow() {
            return new Result(Decision.ALLOW, null);
        }

        private static Result approve(String message) {
            return new Result(Decision.APPROVE, message);
        }

        private static Result deny(String message) {
            return new Result(Decision.DENY, message);
        }

        /** 预检失败：直接返回工具错误（不弹审批，也不带“权限拒绝”前缀）。 */
        private static Result error(String message) {
            return new Result(Decision.ERROR, message);
        }

        public Decision decision() {
            return decision;
        }

        public String message() {
            return message;
        }
    }
}
