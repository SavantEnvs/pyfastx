// libFuzzer harness for the pyfastx CPython extension (lmdu/pyfastx).
// The extension is linked in statically (PyImport_AppendInittab) and the interpreter is embedded once
// in LLVMFuzzerInitialize. Each input is written to a fresh temp dir and handed to a Python driver
// from mayhem/drivers.py that exercises the public API, so the C code (fasta.c, fastq.c, fastx.c,
// index.c, kseq.c, read.c, sequence.c, zran.c) parses the fuzz bytes exactly as a real caller would.
// TARGET selects the driver: 1 fastq, 2 fasta, 3 gz (gzip random access), 4 fastx, 5 .fxi index load.
#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <dirent.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "drivers_py.h"

#ifndef TARGET
#error "define TARGET"
#endif

extern PyObject *PyInit_pyfastx(void);

static PyObject *g_fn;
static char g_base[4096];

static void write_file(const char *path, const uint8_t *d, size_t n) {
  FILE *f = fopen(path, "wb");
  if (!f) return;
  if (n) fwrite(d, 1, n, f);
  fclose(f);
}

static void rm_dir(const char *dir) {
  DIR *d = opendir(dir);
  if (d) {
    struct dirent *e;
    char p[4352];
    while ((e = readdir(d))) {
      if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
      snprintf(p, sizeof p, "%s/%s", dir, e->d_name);
      unlink(p);
    }
    closedir(d);
  }
  rmdir(dir);
}

int LLVMFuzzerInitialize(int *argc, char ***argv) {
  (void)argc; (void)argv;
  // let ASan see Python-object heap overflows done by the extension
  setenv("PYTHONMALLOC", "malloc", 1);
  const char *t = getenv("TMPDIR");
  snprintf(g_base, sizeof g_base, "%s", t && *t ? t : "/tmp");
  PyImport_AppendInittab("pyfastx", PyInit_pyfastx);
  Py_InitializeEx(0);
  PyObject *mod = PyImport_AddModule("fuzzdrv");
  PyObject *dict = PyModule_GetDict(mod);
  PyDict_SetItemString(dict, "__builtins__", PyEval_GetBuiltins());
  PyObject *r = PyRun_String(DRIVERS_PY, Py_file_input, dict, dict);
  if (!r) { PyErr_Print(); abort(); }
  Py_DECREF(r);
#if TARGET == 1
  g_fn = PyDict_GetItemString(dict, "fastq");
#elif TARGET == 2
  g_fn = PyDict_GetItemString(dict, "fasta");
#elif TARGET == 3
  g_fn = PyDict_GetItemString(dict, "gz");
#elif TARGET == 4
  g_fn = PyDict_GetItemString(dict, "fastx");
#else
  g_fn = PyDict_GetItemString(dict, "index_open");
#endif
  if (!g_fn) abort();
  Py_INCREF(g_fn);
  return 0;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  if (size < 1) return -1;  // the first byte selects driver options
  char dir[4200], path[4300], idx[4400];
  snprintf(dir, sizeof dir, "%s/pyfx-XXXXXX", g_base);
  if (!mkdtemp(dir)) return 0;
  unsigned opts = data[0];
  const uint8_t *body = data + 1;
  size_t blen = size - 1;
#if TARGET == 3
  snprintf(path, sizeof path, "%s/input.gz", dir);
  write_file(path, body, blen);
#elif TARGET == 5
  // the fuzz bytes are the .fxi; the sequence file next to it is a small valid one
  const char *seq = (opts & 1) ? "@r1 x\nACGTAC\n+\nIIIIII\n@r2\nGGTT\n+\nHHHH\n"
                               : ">a desc one\nACGTACGTNNACGTAC\nGGTTAA\n>b\nTTGACCA\nACGT\n";
  snprintf(path, sizeof path, "%s/input.%s", dir, (opts & 1) ? "fq" : "fa");
  write_file(path, (const uint8_t *)seq, strlen(seq));
  snprintf(idx, sizeof idx, "%s.fxi", path);
  write_file(idx, body, blen);
#else
  snprintf(path, sizeof path, "%s/input", dir);
  write_file(path, body, blen);
#endif
  (void)idx;
  PyObject *r = PyObject_CallFunction(g_fn, "sI", path, opts);
  if (!r) PyErr_Clear(); else Py_DECREF(r);
  rm_dir(dir);
  return 0;
}
