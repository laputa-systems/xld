int counter = 2;

__attribute__((constructor)) static void setup(void) { counter += 3; }

int from_a(int value) { return value + counter; }
