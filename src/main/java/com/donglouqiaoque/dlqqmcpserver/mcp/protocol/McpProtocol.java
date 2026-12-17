package com.donglouqiaoque.dlqqmcpserver.mcp.protocol;

import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.JsonRpcMessage.Request;
import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.JsonRpcMessage.Response;
import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.McpSchema.Capabilities;
import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.McpSchema.ServerInfo;
import com.google.gson.Gson;
import com.google.gson.JsonObject;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/** 只从当前请求识别协议版本，不在连接、会话或线程上保存协商结果。 */
public final class McpProtocol {
    public static final String VERSION = "io.modelcontextprotocol/protocolVersion";
    public static final String CLIENT_CAPABILITIES = "io.modelcontextprotocol/clientCapabilities";
    private static final String CLIENT_INFO = "io.modelcontextprotocol/clientInfo";
    private static final String SERVER_INFO = "io.modelcontextprotocol/serverInfo";
    private static final Set<String> CACHEABLE = Set.of("server/discover", "tools/list", "prompts/list",
            "resources/list", "resources/read", "resources/templates/list");
    private static final Gson GSON = new Gson();

    private McpProtocol() {}

    public static boolean isLegacyVersion(String version) {
        return version != null && !McpSchema.LATEST_PROTOCOL_VERSION.equals(version)
                && McpSchema.SUPPORTED_VERSIONS.contains(version);
    }

    public static Map<?, ?> metadata(Request request) {
        return request.getParams() != null && request.getParams().get("_meta") instanceof Map<?, ?> meta
                ? meta : Map.of();
    }

    /** 旧客户端也可携带 dsh/sessionId 等业务元数据，不能仅凭 _meta 存在判断协议。 */
    public static boolean usesRequestMetadata(Request request) {
        Map<?, ?> meta = metadata(request);
        return "server/discover".equals(request.getMethod()) || meta.containsKey(VERSION)
                || meta.containsKey(CLIENT_CAPABILITIES) || meta.containsKey(CLIENT_INFO);
    }

    /** 校验新版请求。返回错误时不得进入工作区切换、工具审批或实际调用。 */
    public static Response validate(Request request) {
        if (!usesRequestMetadata(request)) {
            return null;
        }
        Object id = request.getId();
        Map<?, ?> meta = metadata(request);
        if (!(meta.get(VERSION) instanceof String version) || version.isBlank()) {
            return Response.error(id, JsonRpcMessage.ERROR_INVALID_PARAMS, "Missing or invalid " + VERSION);
        }
        if (isLegacyVersion(version)) {
            return Response.error(id, JsonRpcMessage.ERROR_INVALID_PARAMS,
                    "Protocol " + version + " requires an initialize handshake instead of per-request metadata");
        }
        if (!McpSchema.LATEST_PROTOCOL_VERSION.equals(version)) {
            return Response.error(id, JsonRpcMessage.ERROR_UNSUPPORTED_PROTOCOL_VERSION,
                    "Unsupported protocol version", Map.of("requested", version,
                            "supported", McpSchema.SUPPORTED_VERSIONS));
        }
        if (!(meta.get(CLIENT_CAPABILITIES) instanceof Map<?, ?>)) {
            return Response.error(id, JsonRpcMessage.ERROR_INVALID_PARAMS, "Missing or invalid " + CLIENT_CAPABILITIES);
        }
        if (meta.containsKey(CLIENT_INFO) && (!(meta.get(CLIENT_INFO) instanceof Map<?, ?> info)
                || !(info.get("name") instanceof String) || !(info.get("version") instanceof String))) {
            return Response.error(id, JsonRpcMessage.ERROR_INVALID_PARAMS, "Invalid " + CLIENT_INFO);
        }
        if ("initialize".equals(request.getMethod()) || "ping".equals(request.getMethod())) {
            return Response.error(id, JsonRpcMessage.ERROR_METHOD_NOT_FOUND,
                    "Method not available in " + version + ": " + request.getMethod());
        }
        return null;
    }

    public static Map<String, Object> discovery(Capabilities capabilities) {
        // 新版推送需要 subscriptions/listen。未实现订阅时只声明按需查询的能力。
        Map<String, Object> advertised = new LinkedHashMap<>();
        if (capabilities.isTools()) {
            advertised.put("tools", Map.of("listChanged", false));
        }
        if (capabilities.isPrompts()) {
            advertised.put("prompts", Map.of());
        }
        if (capabilities.isResources()) {
            advertised.put("resources", Map.of());
        }
        return Map.of("supportedVersions", McpSchema.SUPPORTED_VERSIONS, "capabilities", advertised,
                "instructions", "dlqq-mcp-server: MCP tools with dlqq_ prefix");
    }

    /** 保留旧版响应结构。新版只将公共字段附加到结果对象，不修改业务对象或回显客户端元数据。 */
    public static Object result(Request request, Object value, ServerInfo serverInfo) {
        if (!usesRequestMetadata(request)) {
            return value;
        }
        JsonObject result = GSON.toJsonTree(value).getAsJsonObject();
        result.addProperty("resultType", "complete");
        JsonObject meta = new JsonObject();
        meta.add(SERVER_INFO, GSON.toJsonTree(serverInfo));
        result.add("_meta", meta);
        if (CACHEABLE.contains(request.getMethod())) {
            // 可见工具受工作区策略影响，不能让中间层跨用户复用列表。
            result.addProperty("ttlMs", 0);
            result.addProperty("cacheScope", "private");
        }
        return result;
    }
}
