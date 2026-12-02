/*
 * dlqq-mcp-server - HTTP launcher (silent GUI launcher)
 *
 * The server now ships a graphical console (system tray + Swing windows), so
 * this launcher is completely headless:
 *
 *   - no console window is created (linked with -mwindows)
 *   - it never reads stdin (no prompts, no "pause")
 *   - the fixed workspace is <dir of this exe>\default_workspace
 *   - it starts the bundled JVM with the HTTP transport and exits silently
 *
 * Steps:
 *   1. cd to the directory that holds this executable
 *   2. verify the release layout (all relative to this exe):
 *        dlqq_mcp_server.jar
 *        java\bin\java.exe
 *        libs\
 *        python\python.exe
 *   3. ensure default_workspace exists (create it when missing)
 *   4. start:  java\bin\java.exe
 *                 -Dfile.encoding=UTF-8
 *                 -Dsun.stdout.encoding=UTF-8
 *                 -Dsun.stderr.encoding=UTF-8
 *                 -jar dlqq_mcp_server.jar
 *                 --transport http --port 49129 --path /mcp
 *                 --workspace "<dir>\default_workspace"
 *   5. the JVM is started with CREATE_NO_WINDOW and this launcher exits
 *      immediately; the server keeps running on its own (tray icon stays).
 *
 * Errors are reported through a message box, because there is no console.
 *
 * Exit codes: 0 when the server was started, 1 when the layout is broken.
 *
 * RULE: keep this file ASCII-only so any source encoding works.
 */

#define WIN32_LEAN_AND_MEAN
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <wchar.h>

#define BUF_CHARS   32768
#define EXIT_LAYOUT 1
#define EXIT_OK     0

/* Directory that holds this executable (no trailing backslash). */
static wchar_t g_dir[MAX_PATH * 2];

/* ------------------------------------------------------------------ */
/* small helpers                                                       */
/* ------------------------------------------------------------------ */

static int is_file(const wchar_t *path)
{
    DWORD attr = GetFileAttributesW(path);
    return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

static int is_dir(const wchar_t *path)
{
    DWORD attr = GetFileAttributesW(path);
    return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

static void path_join(wchar_t *out, size_t outChars, const wchar_t *dir, const wchar_t *rel)
{
    _snwprintf(out, outChars - 1, L"%ls\\%ls", dir, rel);
    out[outChars - 1] = L'\0';
}

/* Show a modal error box; there is no console to print to. */
static void show_error(const wchar_t *detail)
{
    wchar_t message[BUF_CHARS];

    _snwprintf(message, BUF_CHARS - 1,
               L"%ls\n\nLauncher directory:\n%ls\n\n"
               L"The release package is incomplete. Reinstall or restore the missing files.",
               detail, g_dir);
    message[BUF_CHARS - 1] = L'\0';
    MessageBoxW(NULL, message, L"dlqq-mcp-server - cannot start", MB_OK | MB_ICONERROR);
}

/* ------------------------------------------------------------------ */
/* main                                                                */
/* ------------------------------------------------------------------ */

int main(void)
{
    wchar_t jarPath[MAX_PATH * 2];
    wchar_t javaPath[MAX_PATH * 2];
    wchar_t libsPath[MAX_PATH * 2];
    wchar_t pythonPath[MAX_PATH * 2];
    wchar_t workspace[BUF_CHARS];
    static wchar_t cmd[BUF_CHARS];
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    DWORD n;
    wchar_t *slash;

    /* 1. Locate and enter the directory that holds this launcher. */
    n = GetModuleFileNameW(NULL, g_dir, MAX_PATH * 2);
    if (n == 0 || n >= MAX_PATH * 2) {
        return EXIT_LAYOUT;
    }
    slash = wcsrchr(g_dir, L'\\');
    if (slash != NULL) {
        *slash = L'\0';
    }
    SetCurrentDirectoryW(g_dir);

    /* 2. Verify the release layout. */
    path_join(jarPath, MAX_PATH * 2, g_dir, L"dlqq_mcp_server.jar");
    path_join(javaPath, MAX_PATH * 2, g_dir, L"java\\bin\\java.exe");
    path_join(libsPath, MAX_PATH * 2, g_dir, L"libs");
    path_join(pythonPath, MAX_PATH * 2, g_dir, L"python\\python.exe");

    if (!is_file(jarPath)) {
        show_error(L"dlqq_mcp_server.jar was not found next to this launcher.");
        return EXIT_LAYOUT;
    }
    if (!is_file(javaPath)) {
        show_error(L"Bundled Java runtime not found: java\\bin\\java.exe");
        return EXIT_LAYOUT;
    }
    if (!is_dir(libsPath)) {
        show_error(L"Dependency directory not found: libs\\");
        return EXIT_LAYOUT;
    }
    if (!is_file(pythonPath)) {
        show_error(L"Bundled Python runtime not found: python\\python.exe");
        return EXIT_LAYOUT;
    }

    /* 3. Fixed workspace: default_workspace next to this launcher. */
    path_join(workspace, BUF_CHARS, g_dir, L"default_workspace");
    if (!is_dir(workspace)) {
        if (!CreateDirectoryW(workspace, NULL)
                && GetLastError() != ERROR_ALREADY_EXISTS) {
            wchar_t detail[BUF_CHARS];
            _snwprintf(detail, BUF_CHARS - 1,
                       L"Cannot create the workspace directory (error %lu):\n%ls",
                       GetLastError(), workspace);
            detail[BUF_CHARS - 1] = L'\0';
            show_error(detail);
            return EXIT_LAYOUT;
        }
    }

    /* 4. Build the command line. */
    _snwprintf(cmd, BUF_CHARS - 1,
               L"\"%ls\" -Dfile.encoding=UTF-8 -Dsun.stdout.encoding=UTF-8 -Dsun.stderr.encoding=UTF-8"
               L" -jar \"%ls\" --transport http --port 49129 --path /mcp --workspace \"%ls\"",
               javaPath, jarPath, workspace);
    cmd[BUF_CHARS - 1] = L'\0';

    /*
     * 5. Start the JVM detached and without a console window.
     *
     * DETACHED_PROCESS would drop the console entirely, but the server may
     * still write to stdout/stderr; CREATE_NO_WINDOW is safer because it keeps
     * valid standard handles while showing no window. The child is not
     * attached to this launcher's (non-existent) console, so it survives after
     * this process exits and keeps its tray icon alive.
     */
    ZeroMemory(&si, sizeof(si));
    ZeroMemory(&pi, sizeof(pi));
    si.cb = sizeof(si);

    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE,
                        CREATE_NO_WINDOW | CREATE_BREAKAWAY_FROM_JOB,
                        NULL, g_dir, &si, &pi)) {
        /* CREATE_BREAKAWAY_FROM_JOB fails when the job forbids breakaway. */
        if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE,
                            CREATE_NO_WINDOW, NULL, g_dir, &si, &pi)) {
            wchar_t detail[BUF_CHARS];
            _snwprintf(detail, BUF_CHARS - 1,
                       L"Failed to start the bundled Java runtime (error %lu).",
                       GetLastError());
            detail[BUF_CHARS - 1] = L'\0';
            show_error(detail);
            return EXIT_LAYOUT;
        }
    }

    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);

    return EXIT_OK;
}
