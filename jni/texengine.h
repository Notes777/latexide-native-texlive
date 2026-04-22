/*
 * texengine.h — JNI interface declarations for libtexengine.so
 *
 * Java class: com.texengine.TexEngine
 *
 * This header exposes the four engine entry points that are
 * called from the JNI bridge in texengine.c.
 */
#ifndef TEXENGINE_H
#define TEXENGINE_H

#ifdef __cplusplus
extern "C" {
#endif

#include <jni.h>

/* ──────────────────────────────────────────────────────────
 * Engine main-function declarations
 * Each engine is compiled with its main() renamed to
 * <name>_main() via llvm-objcopy --redefine-sym.
 * ────────────────────────────────────────────────────────── */
extern int pdftex_main(int argc, char *argv[]);
extern int xetex_main (int argc, char *argv[]);
extern int luatex_main(int argc, char *argv[]);
extern int bibtex_main(int argc, char *argv[]);

/* ──────────────────────────────────────────────────────────
 * JNI function declarations
 * Registered with package: com.texengine, class: TexEngine
 * ────────────────────────────────────────────────────────── */

/*
 * runPdfLatex — compile a .tex file with pdflatex
 *   input:  absolute path to the input .tex file
 *   outDir: directory where output files are written
 * Returns 0 on success, non-zero on failure.
 */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runPdfLatex(
    JNIEnv *env, jobject thiz,
    jstring input, jstring outDir);

/*
 * runXeLatex — compile a .tex file with xelatex
 *   input:  absolute path to the input .tex file
 *   outDir: directory where output files are written
 * Returns 0 on success, non-zero on failure.
 */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runXeLatex(
    JNIEnv *env, jobject thiz,
    jstring input, jstring outDir);

/*
 * runLuaLatex — compile a .tex file with lualatex
 *   input:  absolute path to the input .tex file
 *   outDir: directory where output files are written
 * Returns 0 on success, non-zero on failure.
 */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runLuaLatex(
    JNIEnv *env, jobject thiz,
    jstring input, jstring outDir);

/*
 * runBibtex — process a .aux file with bibtex
 *   auxFile: absolute path to the .aux file
 * Returns 0 on success, non-zero on failure.
 */
JNIEXPORT jint JNICALL
Java_com_texengine_TexEngine_runBibtex(
    JNIEnv *env, jobject thiz,
    jstring auxFile);

#ifdef __cplusplus
}
#endif

#endif /* TEXENGINE_H */
