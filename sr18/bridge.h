// The helper as a function, for the Android app, which cannot start programs that use a USB device.
#pragma once
#include "transport/sr18_serial.h"

#include <functional>
#include <string>
#include <vector>

// Runs until told to quit. args are those of the program, without its name. Commands come in on one
// file descriptor and frames go out on the other; both are closed by the time it returns. rx and tx
// are the sensor's ports, already open and from here on the SDK's, or null with --sim. plugged tells
// whether they still are.
int run_bridge(const std::vector<std::string>& args, int in, int out, sr18::ISerial* rx, sr18::ISerial* tx,
               const std::function<bool()>& plugged);
