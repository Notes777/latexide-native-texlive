/*
 * texengine.c — JNI bridge for Android TeX engine library
 *
 * Implements the four JNI-exported functions declared in texengine.h.
 * Each function:
 *   1. Converts JNI string arguments to C strings.
 *   2. Builds an argv[] array matching the engine's command-line interface.
 *   3. Uses fork()+waitpid() to execute the engine in a child process,
 *      isolating its global state (kpathsea, synctex, font caches, etc.)
 *      from the calling thread and from subsequent engine calls.
 *   4. Returns the engine exit code to Java.
 *
 * Linking note:
 *   The engine symbols pdftex_main(), xetex_main(), luatex_main(),
 *   bibtex_main() are satisfied by the static engine archives linked
 *   into this shared library.  main() in each archive was renamed with
 *   llvm-objcopy --redefine-sym during the build so that all four
 *   engines can coexist in a single address space.
 */

#include "texengine.h"

#include <android/log.h>
#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define LOG_TAG "TexEngine"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO,  LOG_TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN,  LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

/* Maximum number of argv[] entries we'll build for an engine. */
#define MAX_ARGV 64

/* ──────────────────────────────────────────────────────────────
 * Internal: JNI jstring → malloc'd C string (caller must free).
 * Returns NULL and throws a RuntimeException on error.
 * ────────────────────────────────────────────────────────────── */
static char *jstring_to_cstr(JNIEnv *env, jstring js)
{
    if (js == NULL) {
        (*env)->ThrowNew(env,
            (*env)->FindClass(env, "java/lang/NullPointerException"),
            "Null JNI string argument");
        return NULL;
    }
    const char *tmp = (*env)->GetStringUTFChars(env, js, NULL);
    if (tmp == NULL) return NULL;          /* OutOfMemoryError already thrown */
    char *result = strdup(tmp);
    (*env)->ReleaseStringUTFChars(env, js, tmp);
    if (result == NULL) {
        (*env)->ThrowNew(env,
            (*env)->FindClass(env, "java/lang/OutOfMemoryError"),
            "strdup failed");
    }
    return result;
}

/* ──────────────────────────────────────────────────────────────
 * Internal: run an engine function in a forked child process.
 *
 * This isolation strategy is required because TeX engines use
 * extensive global/static state (kpathsea path cache, synctex
 * state, font managers, etc.) that cannot be reliably reset
 * between runs in the same process.
 *
 * Parameters:
 *   engine_name  — used for logging only
 *   engine_main  — function pointer to the renamed main()
 *   argc / argv  — command-line arguments (argv[0] = engine name)
 *
 * Returns:
 *   exit status of the child process (0 = success), or -1 on fork error.
 * ────────────────────────────────────────────────────────────── */
static jint run_engine_forked(
    const char *engine_name,
    int (*engine_main)(int, char **),
    int argc, char **argv)
{
    LOGI("Launching %s (argc=%d)", engine_name, argc);
    for (int i = 0; i < argc; i++) {
        LOGI("  argv[%d] = %s", i, argv[i]);
    }

    pid_t pid = fork();
    if (pid < 0) {
        LOGE("fork() failed for %s: %s", engine_name, strerror(errno));
        return (jint)-1;
    }

    if (pid == 0) {
        /* ── Child process ── */
        int rc = engine_main(argc, argv);
        /* Use _exit to avoid flushing stdio buffers or running atexit
         * handlers that belong to the parent's state. */
        _exit(rc);
        /* unreachable */
    }

    /* ── Parent process: wait for child ── */
    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(pid, &status, 0);
    } while (waited == -1 && errno == EINTR);

    if (waited < 0) {
        LOGE("waitpid() failed for %s: %s", engine_name, strerror(errno));
        return (jint)-1;
    }

    if (WIFEXITED(status)) {
        int exit_code = WEXITSTATUS(status);
        if (exit_code == 0) {
            LOGI("%s finished successfully", engine_name);
        } else {
            LOGW("%s exited with code %d", engine_name, exit_code);
        }
        return (jint)exit_code;
    }

    if (WIFSIGNALED(status)) {
        LOGE("%s killed by signal %d", engine_name, WTERMSIG(status));
        return (jint)-1;
    }

    LOGE("%s: unknown wait status 0x%x", engine_name, (unsigned)status);
    return (jint)-1;
}

/* ──────────────────────────────────────────────────────────────
 * Internal: build argv for a latex-family engine.
 *
 *   argv[0] = engine_name
 *   argv[1] = "-synctex=1"
 *   argv[2] = "-interaction=nonstopmode"
 *   argv[3] = "-output-directory=<outDir>"
 *   argv[4] = "<input>"
 *   argv[5] = NULL
 *
 * The caller must free each string and the array itself.
 * ────────────────────────────────────────────────────────────── */
static int build_latex_argv(
    char **argv,      /* output: populated argv, caller provides MAX_ARGV slots */
    const char *engine_name,
    const char *input_path,
    const char *out_dir)
{
    /* Use dynamic allocation for the flag to handle arbitrarily long paths. */
    const char prefix[] = "-output-directory=";
    size_t flag_len = sizeof(prefix) + strlen(out_dir);
    char *out_dir_flag = (char *)malloc(flag_len);
    if (!out_dir_flag) return -1;
    snprintf(out_dir_flag, flag_len, "%s%s", prefix, out_dir);

    int i = 0;
    argv[i++] = strdup(engine_name);
    argv[i++] = strdup("-synctex=1");
    argv[i++] = strdup("-interaction=nonstopmode");
    argv[i++] = out_dir_flag;  /* already allocated — freed by free_argv */
    argv[i++] = strdup(input_path);
    argv[i]   = NULL;
    return i;
}

/* Free an argv[] built by build_latex_argv / build_bibtex_argv */
static void free_argv(char **argv, int argc)
{
    for (int i = 0; i < argc; i++) {
        free(argv[i]);
        argv[i] = NULL;
    }
}

/* ──────────────────────────────────────────────────────────────
 * JNI: runPdfLatex
 * ────────────────────────────────────────────────────────────── */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runPdfLatex(
    JNIEnv *env, jobject thiz,
    jstring input, jstring outDir)
{
    (void)thiz;

    char *input_path = jstring_to_cstr(env, input);
    char *out_dir    = jstring_to_cstr(env, outDir);
    if (!input_path || !out_dir) {
        free(input_path);
        free(out_dir);
        return (jint)-1;
    }

    char *argv[MAX_ARGV];
    int argc = build_latex_argv(argv, "pdflatex", input_path, out_dir);
    free(input_path);
    free(out_dir);
    if (argc < 0) return (jint)-1;

    jint rc = run_engine_forked("pdflatex", pdftex_main, argc, argv);
    free_argv(argv, argc);
    return rc;
}

/* ──────────────────────────────────────────────────────────────
 * JNI: runXeLatex
 * ────────────────────────────────────────────────────────────── */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runXeLatex(
    JNIEnv *env, jobject thiz,
    jstring input, jstring outDir)
{
    (void)thiz;

    char *input_path = jstring_to_cstr(env, input);
    char *out_dir    = jstring_to_cstr(env, outDir);
    if (!input_path || !out_dir) {
        free(input_path);
        free(out_dir);
        return (jint)-1;
    }

    char *argv[MAX_ARGV];
    int argc = build_latex_argv(argv, "xelatex", input_path, out_dir);
    free(input_path);
    free(out_dir);
    if (argc < 0) return (jint)-1;

    jint rc = run_engine_forked("xelatex", xetex_main, argc, argv);
    free_argv(argv, argc);
    return rc;
}

/* ──────────────────────────────────────────────────────────────
 * JNI: runLuaLatex
 * ────────────────────────────────────────────────────────────── */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runLuaLatex(
    JNIEnv *env, jobject thiz,
    jstring input, jstring outDir)
{
    (void)thiz;

    char *input_path = jstring_to_cstr(env, input);
    char *out_dir    = jstring_to_cstr(env, outDir);
    if (!input_path || !out_dir) {
        free(input_path);
        free(out_dir);
        return (jint)-1;
    }

    char *argv[MAX_ARGV];
    int argc = build_latex_argv(argv, "lualatex", input_path, out_dir);
    free(input_path);
    free(out_dir);
    if (argc < 0) return (jint)-1;

    jint rc = run_engine_forked("lualatex", luatex_main, argc, argv);
    free_argv(argv, argc);
    return rc;
}

/* ──────────────────────────────────────────────────────────────
 * JNI: runBibtex
 * ────────────────────────────────────────────────────────────── */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runBibtex(
    JNIEnv *env, jobject thiz,
    jstring auxFile)
{
    (void)thiz;

    char *aux_path = jstring_to_cstr(env, auxFile);
    if (!aux_path) return (jint)-1;

    /* BibTeX takes the .aux file base name (without extension).
     * Use dynamic allocation to handle arbitrarily long paths. */
    size_t aux_len = strlen(aux_path);
    char *base = (char *)malloc(aux_len + 1);
    if (!base) {
        free(aux_path);
        (*env)->ThrowNew(env,
            (*env)->FindClass(env, "java/lang/OutOfMemoryError"),
            "malloc failed for aux path");
        return (jint)-1;
    }
    memcpy(base, aux_path, aux_len + 1);
    free(aux_path);

    /* Strip trailing .aux extension if present */
    size_t len = aux_len;
    if (len > 4 && strcmp(base + len - 4, ".aux") == 0) {
        base[len - 4] = '\0';
    }

    char *argv[MAX_ARGV];
    int i = 0;
    argv[i++] = strdup("bibtex");
    argv[i++] = base;  /* base is already malloc'd; free_argv will free it */
    argv[i]   = NULL;
    int argc  = i;

    jint rc = run_engine_forked("bibtex", bibtex_main, argc, argv);
    free_argv(argv, argc);
    return rc;
}
