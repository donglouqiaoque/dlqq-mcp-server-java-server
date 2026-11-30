package com.donglouqiaoque.dlqqmcpserver.mcp.protocol;

/**
 * 工具内部失败异常：携带明确的 {@link McpSchema.ResultCode}，
 * 由工具入口统一转换为错误结果，禁止再通过返回文本前缀判断成败。
 */
public class ToolResultException extends RuntimeException {

    private final McpSchema.ResultCode resultCode;

    public ToolResultException(McpSchema.ResultCode resultCode, String message) {
        super(message);
        this.resultCode = resultCode == null ? McpSchema.ResultCode.FAILURE : resultCode;
    }

    public McpSchema.ResultCode getResultCode() {
        return resultCode;
    }
}