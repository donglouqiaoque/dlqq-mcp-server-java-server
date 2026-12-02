package com.donglouqiaoque.dlqqmcpserver.mcp.tools;

import javax.swing.JFrame;
import javax.swing.JScrollPane;
import javax.swing.JTextArea;
import java.awt.Dimension;

/**
 * 对话框通用外观工具：统一窗口图标与按内容自适应窗口大小。
 *
 * <p>对话框只在标题栏设置一次 LOGO（见 {@link #applyIcon}），内容区不再重复绘制，
 * 避免同一个 LOGO 在一个窗口里出现两次。</p>
 */
final class DialogUi {

    private DialogUi() {
    }

    /**
     * 设置窗口标题栏 LOGO，并统一窗口行为：始终置顶（避免被后续弹窗遮挡）。
     */
    static void applyIcon(JFrame frame, String toolName) {
        LogoLoader.applyTo(frame, toolName);
        frame.setAlwaysOnTop(true);
    }

    /**
     * 按内容自适应大小并居中；最小尺寸等于内容尺寸，避免出现滚动或需要手动放大。
     */
    static void fit(JFrame frame) {
        frame.pack();
        frame.setMinimumSize(frame.getSize());
        frame.setLocationRelativeTo(null);
    }

    /**
     * 根据消息文本估算显示区域大小，避免窗口被压成一小块。
     */
    static void sizeMessageArea(JTextArea area, JScrollPane scroll, String message) {
        int width = 560;
        int charsPerLine = Math.max(24, (width - 24) / 8);
        int lines = 0;
        String[] textLines = message == null ? new String[0] : message.split("\n", -1);
        for (String line : textLines) {
            lines += Math.max(1, (line.length() + charsPerLine - 1) / charsPerLine);
        }
        int height = Math.min(420, Math.max(120, lines * 22 + 16));
        area.setColumns(charsPerLine);
        area.setRows(Math.max(3, lines));
        scroll.setPreferredSize(new Dimension(width, height));
    }
}
