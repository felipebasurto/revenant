// Exists only so that a process named imac-pantalla runs while the app is connected.
// Ends when the app closes the pipe, or dies.
#include <unistd.h>

int main(void) {
    char byte;
    while (read(0, &byte, 1) > 0) {}
    return 0;
}
