#include <gmp.h>
int main(void) { mpz_t x; mpz_init(x); mpz_powm_sec(x, x, x, x); mpz_clear(x); return 0; }
