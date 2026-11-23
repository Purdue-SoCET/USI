#include <stdio.h>
#include "pico/stdlib.h"
#include "hardware/spi.h"
#include "hardware/gpio.h"

void setup_spi_old(uint baud, spi_inst_t * spi, uint data_size);
void setup_spi(void);
void setup_i2c(void);
void setup_uart(void);

void test_spi(uint16_t * tx, uint16_t * rx, uint buff_len);

void test_vectors(void);
void test_vectors_i2c(void);
void test_vectors_uart(void);
