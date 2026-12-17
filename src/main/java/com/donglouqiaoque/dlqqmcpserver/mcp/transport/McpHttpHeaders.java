package com.donglouqiaoque.dlqqmcpserver.mcp.transport;

import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.JsonRpcMessage.Request;
import com.donglouqiaoque.dlqqmcpserver.mcp.protocol.McpProtocol;
import com.sun.net.httpserver.Headers;

import java.net.URI;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.List;

/** Streamable HTTP 的传输校验，在解析工作区或执行任何工具之前完成。 */
final class McpHttpHeaders {
    static final String VERSION = "MCP-Protocol-Version";
    private static final String METHOD = "Mcp-Method";
    private static final String NAME = "Mcp-Name";
    private static final String BASE64_PREFIX = "=?base64?";

    private McpHttpHeaders() {}

    /** 无 Origin 的原生客户端不受影响。只允许本地浏览器来源，不按客户端提供的 Host 判断。 */
    static boolean validOrigin(Headers headers) {
        if (!headers.containsKey("Origin")) {
            return true;
        }
        String value = single(headers, "Origin");
        if (value == null) {
            return false;
        }
        try {
            URI origin = URI.create(value);
            String host = origin.getHost();
            return ("http".equalsIgnoreCase(origin.getScheme()) || "https".equalsIgnoreCase(origin.getScheme()))
                    && ("localhost".equalsIgnoreCase(host) || "127.0.0.1".equals(host) || "[::1]".equals(host))
                    && origin.getRawUserInfo() == null && origin.getRawQuery() == null
                    && origin.getRawFragment() == null && "".equals(origin.getRawPath())
                    && !value.endsWith(":") && origin.getPort() <= 65535;
        } catch (IllegalArgumentException invalid) {
            return false;
        }
    }

    /** 返回第一个缺少、重复或与正文不一致的头名称。旧版请求允许不带协议头。 */
    static String mismatch(Headers headers, Request request) {
        String version = single(headers, VERSION);
        if (!McpProtocol.usesRequestMetadata(request) && !headers.containsKey(METHOD) && !headers.containsKey(NAME)
                && (!headers.containsKey(VERSION) || McpProtocol.isLegacyVersion(version))) {
            return null;
        }
        if (version == null || !version.equals(McpProtocol.metadata(request).get(McpProtocol.VERSION))) {
            return VERSION;
        }
        if (!request.getMethod().equals(single(headers, METHOD))) {
            return METHOD;
        }
        String key = switch (request.getMethod()) {
            case "tools/call", "prompts/get" -> "name";
            case "resources/read" -> "uri";
            default -> null;
        };
        if (key == null) {
            return headers.containsKey(NAME) ? NAME : null;
        }
        Object expected = request.getParams().get(key);
        return expected instanceof String name && name.equals(decodedName(single(headers, NAME))) ? null : NAME;
    }

    private static String single(Headers headers, String name) {
        List<String> values = headers.get(name);
        return values != null && values.size() == 1 ? values.getFirst() : null;
    }

    private static String decodedName(String value) {
        if (value == null || value.chars().anyMatch(c -> c < 0x20 || c > 0x7e)) {
            return null;
        }
        if (!value.startsWith(BASE64_PREFIX) || !value.endsWith("?=")) {
            return value;
        }
        int end = value.length() - 2;
        if (end < BASE64_PREFIX.length()) {
            return null;
        }
        try {
            byte[] bytes = Base64.getDecoder().decode(value.substring(BASE64_PREFIX.length(), end));
            return StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString();
        } catch (IllegalArgumentException | CharacterCodingException invalid) {
            return null;
        }
    }
}
