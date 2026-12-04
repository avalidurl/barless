CC     ?= clang
CFLAGS ?= -framework Foundation -framework AppKit -framework IOKit -O2 -Wall
SRC     = barless.m
BIN     = barless

.PHONY: all clean install uninstall status

all: $(BIN)

$(BIN): $(SRC)
	$(CC) $(CFLAGS) -o $@ $(SRC)

clean:
	rm -f $(BIN)

install:
	./install.sh

uninstall:
	./uninstall.sh

status:
	./status.sh
