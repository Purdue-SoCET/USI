#include <stdio.h>
#include "pico/stdlib.h"
#include "hardware/spi.h"
#include "hardware/uart.h"
#include "hardware/structs/io_bank0.h"
#include "usi_tests.h"

#define USI_TIMEOUT_MS 30000
#define USI_I2C_ADDRESS 0x52
#define USI_UART_BAUD 115200
#define USI_I2C_SDA_IN 40
#define USI_I2C_SCL_IN 41
#define USI_I2C_SDA_OUT 42
#define USI_I2C_SCL_OUT 43
#define USI_SPI_TEST_DELAY_MS 10000u
#define USI_SPI_VECTOR_BYTES 4u

void setup_i2c(void)
{
    gpio_init(USI_I2C_SDA_IN);
    gpio_set_dir(USI_I2C_SDA_IN, GPIO_IN);
    gpio_disable_pulls(USI_I2C_SDA_IN);
    gpio_init(USI_I2C_SCL_IN);
    gpio_set_dir(USI_I2C_SCL_IN, GPIO_IN);
    gpio_disable_pulls(USI_I2C_SCL_IN);

    gpio_init(USI_I2C_SDA_OUT);
    gpio_put(USI_I2C_SDA_OUT, 1);
    gpio_set_dir(USI_I2C_SDA_OUT, GPIO_OUT);
    gpio_init(USI_I2C_SCL_OUT);
    gpio_put(USI_I2C_SCL_OUT, 1);
    gpio_set_dir(USI_I2C_SCL_OUT, GPIO_OUT);
}

static bool i2c_wait_scl(bool level, absolute_time_t deadline)
{
    while (gpio_get(USI_I2C_SCL_IN) != level) {
        if (time_reached(deadline))
            return false;
        tight_loop_contents();
    }
    return !time_reached(deadline);
}

static bool i2c_wait_condition(bool start, absolute_time_t deadline)
{
    bool previous_sda = gpio_get(USI_I2C_SDA_IN);
    bool previous_scl = gpio_get(USI_I2C_SCL_IN);
    while (!time_reached(deadline)) {
        bool scl = gpio_get(USI_I2C_SCL_IN);
        bool sda = gpio_get(USI_I2C_SDA_IN);
        if (previous_scl && scl && previous_sda != sda && sda == !start)
            return true;
        previous_sda = sda;
        previous_scl = scl;
        tight_loop_contents();
    }
    return false;
}

static bool i2c_receive_byte(uint8_t *value, absolute_time_t deadline)
{
    *value = 0;
    for (unsigned bit = 0; bit < 8; bit++) {
        if (!i2c_wait_scl(false, deadline) || !i2c_wait_scl(true, deadline))
            return false;
        *value = (uint8_t)((*value << 1) | gpio_get(USI_I2C_SDA_IN));
        if (!i2c_wait_scl(false, deadline))
            return false;
    }
    return true;
}

static bool i2c_send_ack(bool acknowledge, absolute_time_t deadline)
{
    gpio_put(USI_I2C_SDA_OUT, !acknowledge);
    bool ok = i2c_wait_scl(true, deadline) && i2c_wait_scl(false, deadline);
    gpio_put(USI_I2C_SDA_OUT, 1);
    return ok;
}

static bool i2c_send_byte(uint8_t value, bool *acknowledged,
                          absolute_time_t deadline)
{
    for (unsigned bit = 0; bit < 8; bit++) {
        gpio_put(USI_I2C_SDA_OUT, (value & 0x80u) != 0);
        if (!i2c_wait_scl(true, deadline) || !i2c_wait_scl(false, deadline))
            return false;
        value <<= 1;
    }
    gpio_put(USI_I2C_SDA_OUT, 1);
    if (!i2c_wait_scl(true, deadline))
        return false;
    *acknowledged = !gpio_get(USI_I2C_SDA_IN);
    return i2c_wait_scl(false, deadline);
}

void setup_uart(void)
{

    uart_init(uart1, USI_UART_BAUD);
    gpio_set_function(40, GPIO_FUNC_UART);
    gpio_set_function(41, GPIO_FUNC_UART);
    uart_set_hw_flow(uart1, false, false);
    uart_set_format(uart1, 8, 1, UART_PARITY_NONE);
    uart_set_fifo_enabled(uart1, true);
    uart_set_translate_crlf(uart1, false);
}

void test_vectors_i2c(void)
{
    const uint8_t expected[] = {0x96, 0xA5, 0x3C};
    const uint8_t tx[] = {0xEE, 0x76, 0x67, 0x4C};
    unsigned received = 0, sent = 0;
    bool matched = true, completed = false;
    uint8_t value;

    setup_i2c();
    printf("Split I2C ready: address 0x%02X, SDA_IN=40, SCL_IN=41, "
           "SDA_OUT=42, SCL_OUT=43. Release Urbana BTN0 now.\n",
           USI_I2C_ADDRESS);
    absolute_time_t deadline = make_timeout_time_ms(USI_TIMEOUT_MS);

    if (!i2c_wait_condition(true, deadline) ||
        !i2c_receive_byte(&value, deadline))
        goto finish;
    bool addressed = value == (USI_I2C_ADDRESS << 1);
    if (!i2c_send_ack(addressed, deadline) || !addressed)
        goto finish;

    for (unsigned i = 0; i < sizeof(expected); i++) {
        if (!i2c_receive_byte(&value, deadline))
            goto finish;
        if (value != expected[i])
            matched = false;
        received++;
        if (!i2c_send_ack(true, deadline))
            goto finish;
    }

    if (!i2c_wait_condition(true, deadline) ||
        !i2c_receive_byte(&value, deadline))
        goto finish;
    addressed = value == ((USI_I2C_ADDRESS << 1) | 1);
    if (!i2c_send_ack(addressed, deadline) || !addressed)
        goto finish;

    for (unsigned i = 0; i < sizeof(tx); i++) {
        bool acknowledged;
        if (!i2c_send_byte(tx[i], &acknowledged, deadline))
            goto finish;
        sent++;
        if (acknowledged != (i + 1 < sizeof(tx)))
            goto finish;
    }
    completed = i2c_wait_condition(false, deadline);

finish:
    gpio_put(USI_I2C_SDA_OUT, 1);
    gpio_put(USI_I2C_SCL_OUT, 1);
    printf("I2C %s: RX=%u/%u, TX=%u/%u%s\n",
           completed && matched ? "PASS" : "FAIL",
           received, (unsigned)sizeof(expected), sent, (unsigned)sizeof(tx),
           completed ? "" : " (timeout or protocol mismatch)");
}

void test_vectors_uart(void)
{
    const uint8_t tx[] = {0xEE, 0x76, 0x67, 0x4C};
    const uint8_t expected[] = {0x00, 0x00, 0x00, 0x00};
    uint8_t rx[sizeof(expected)] = {0};
    unsigned received = 0;
    bool matched = true;

    setup_uart();
    while (uart_is_readable(uart1))
        (void)uart_getc(uart1);

    printf("UART ready: %u baud, 8N1, TX=40, RX=41. "
           "Release Urbana BTN0 now; FPGA sends four zero bytes first.\n",
           USI_UART_BAUD);
    absolute_time_t deadline = make_timeout_time_ms(USI_TIMEOUT_MS);
    while (received < sizeof(rx) && !time_reached(deadline)) {
        if (uart_is_readable(uart1)) {

            uint32_t data = uart_get_hw(uart1)->dr;
            rx[received] = (uint8_t)data;
            if ((data & 0xF00u) || rx[received] != expected[received])
                matched = false;
            received++;
        }
        tight_loop_contents();
    }

    if (received == sizeof(rx)) {

        uart_write_blocking(uart1, tx, sizeof(tx));
        uart_tx_wait_blocking(uart1);
    }
    printf("UART %s: RX=%u/%u:",
           received == sizeof(rx) && matched ? "PASS" : "FAIL",
           received, (unsigned)sizeof(rx));
    for (unsigned i = 0; i < received; i++)
        printf(" %02X", (unsigned)rx[i]);
    printf("%s\n", received == sizeof(rx) ? "" : " (timeout)");
    uart_deinit(uart1);
}

static uint32_t pin_edges(uint gpio)
{

    return (io_bank0_hw->intr[gpio / 8] >> (4 * (gpio % 8))) &
           (GPIO_IRQ_EDGE_FALL | GPIO_IRQ_EDGE_RISE);
}

static unsigned watch_spi_rx(uint8_t rx[USI_SPI_VECTOR_BYTES])
{
    const uint32_t edges = GPIO_IRQ_EDGE_FALL | GPIO_IRQ_EDGE_RISE;

    gpio_acknowledge_irq(40, edges);
    gpio_acknowledge_irq(41, edges);
    gpio_acknowledge_irq(42, edges);

    gpio_put(24, 1);
    printf("Response queued. Release Urbana BTN0 now.\n");

    unsigned received = 0;
    absolute_time_t next_print = get_absolute_time();
    absolute_time_t deadline = make_timeout_time_ms(USI_TIMEOUT_MS);

    while (!time_reached(deadline)) {
        while (received < USI_SPI_VECTOR_BYTES && spi_is_readable(spi1)) {
            rx[received++] = (uint8_t)spi_get_hw(spi1)->dr;
        }

        if (received == USI_SPI_VECTOR_BYTES || time_reached(next_print)) {
            uint32_t cs_edges = pin_edges(41);
            printf("CSn=%d fall=%d rise=%d | MOSI=%d changed=%d | "
                   "SCK=%d changed=%d | RX=%u/%u\n",
                   (int)gpio_get(41),
                   (cs_edges & GPIO_IRQ_EDGE_FALL) != 0,
                   (cs_edges & GPIO_IRQ_EDGE_RISE) != 0,
                   (int)gpio_get(40), pin_edges(40) != 0,
                   (int)gpio_get(42), pin_edges(42) != 0,
                   received, USI_SPI_VECTOR_BYTES);
            next_print = make_timeout_time_ms(1000);
        }

        if (received == USI_SPI_VECTOR_BYTES)
            break;

        tight_loop_contents();
    }
    return received;
}

void setup_spi(void)
{
    spi_init(spi1, 125000);
    spi_set_format(spi1, 8, SPI_CPOL_0, SPI_CPHA_0, SPI_MSB_FIRST);
    spi_set_slave(spi1, true);

    gpio_set_function(40, GPIO_FUNC_SPI);
    gpio_set_function(41, GPIO_FUNC_SPI);
    gpio_set_function(42, GPIO_FUNC_SPI);
    gpio_set_function(43, GPIO_FUNC_SPI);

    gpio_init(24);
    gpio_set_dir(24, GPIO_OUT);
    gpio_put(24, 0);
}

void test_vectors(void)
{
    static const uint8_t vectors[][USI_SPI_VECTOR_BYTES] = {
        {0xAB, 0xCD, 0xEF, 0x11},
        {0x00, 0x00, 0x00, 0x00},
        {0xFF, 0xFF, 0xFF, 0xFF},
        {0xAA, 0x55, 0xAA, 0x55},
        {0x01, 0x02, 0x04, 0x08},
    };
    const unsigned vector_count = sizeof(vectors) / sizeof(vectors[0]);

    for (unsigned round = 0; round < vector_count; round++) {
        uint8_t rx[USI_SPI_VECTOR_BYTES];

        setup_spi();
        printf("SPI test %u/%u, TX:", round + 1, vector_count);
        for (unsigned i = 0; i < USI_SPI_VECTOR_BYTES; i++)
            printf(" %02X", (unsigned)vectors[round][i]);
        printf("\n");

        for (unsigned i = 0; i < USI_SPI_VECTOR_BYTES; i++) {
            while (!spi_is_writable(spi1))
                tight_loop_contents();
            spi_get_hw(spi1)->dr = vectors[round][i];
        }

        unsigned received = watch_spi_rx(rx);
        gpio_put(24, 0);

        bool rx_ok = received == USI_SPI_VECTOR_BYTES;
        printf("FPGA sent (%u/%u):", received, USI_SPI_VECTOR_BYTES);
        for (unsigned i = 0; i < received; i++) {
            printf(" %02X", (unsigned)rx[i]);
            if (rx[i] != 0)
                rx_ok = false;
        }
        printf("\nSPI RX %s%s\n", rx_ok ? "PASS" : "FAIL",
               received < USI_SPI_VECTOR_BYTES ? " (timeout)" : "");

        if (round + 1 < vector_count) {
            printf("Hold Urbana BTN0 until the LED turns green for the next test "
                   "in %u seconds.\n", USI_SPI_TEST_DELAY_MS / 1000);
            sleep_ms(USI_SPI_TEST_DELAY_MS);
        }
    }
}
