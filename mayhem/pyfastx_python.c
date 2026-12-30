// A python interpreter with the pyfastx extension built in (static). build.sh compiles it with the
// project's normal flags; test.sh runs the unit tests through it.
#include <Python.h>
extern PyObject *PyInit_pyfastx(void);
int main(int argc, char **argv) {
  PyImport_AppendInittab("pyfastx", PyInit_pyfastx);
  return Py_BytesMain(argc, argv);
}
