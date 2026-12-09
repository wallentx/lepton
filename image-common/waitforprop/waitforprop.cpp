/*
 * waitforprop: wait for a system property from the command line.
 *
 *   waitforprop [-t SECONDS] KEY [VALUE]
 *
 * With VALUE, waits until KEY is set to exactly VALUE. Without it, waits until
 * KEY exists (with any value). Instead of polling getprop in a loop, this sleeps
 * on the property area through android::base::WaitForProperty(Creation), so it
 * returns as soon as the property changes.
 *
 * Exit status: 0 once the property matched, 2 on usage errors, 3 on timeout (or if
 * the property area is not usable). 1 is left out on purpose: it is what the
 * dynamic linker exits with when waitforprop cannot even be started yet, e.g. by
 * `podman exec` early during boot, before /linkerconfig has been generated.
 */

#include <getopt.h>
#include <stdio.h>
#include <stdlib.h>

#include <chrono>
#include <cmath>
#include <string>

#include <android-base/properties.h>

static constexpr int kExitUsage = 2;
static constexpr int kExitTimeout = 3;

static void Usage(FILE* out) {
    fprintf(out,
            "Usage: waitforprop [-t SECONDS] KEY [VALUE]\n"
            "\n"
            "Wait until the system property KEY is set to VALUE or, without VALUE,\n"
            "until KEY exists.\n"
            "\n"
            "  -t, --timeout SECONDS  give up after SECONDS (fractions allowed, e.g. 0.5);\n"
            "                         without it, wait forever\n"
            "  -h, --help             show this help\n"
            "\n"
            "Exit status: 0 if the property matched, 2 on usage errors, 3 on timeout.\n");
}

// Parses a non-negative number of seconds into milliseconds.
static bool ParseTimeout(const char* arg, std::chrono::milliseconds* out) {
    char* end = nullptr;
    double seconds = strtod(arg, &end);
    if (end == arg || *end != '\0' || !std::isfinite(seconds) || seconds < 0) {
        return false;
    }
    // Clamp so the conversion cannot overflow; this is ~292 million years anyway.
    double ms = seconds * 1000.0;
    if (ms >= static_cast<double>(std::chrono::milliseconds::max().count())) {
        *out = std::chrono::milliseconds::max();
    } else {
        *out = std::chrono::milliseconds(static_cast<std::chrono::milliseconds::rep>(std::ceil(ms)));
    }
    return true;
}

int main(int argc, char** argv) {
    static const struct option kLongOptions[] = {
            {"timeout", required_argument, nullptr, 't'},
            {"help", no_argument, nullptr, 'h'},
            {nullptr, 0, nullptr, 0},
    };

    auto timeout = std::chrono::milliseconds::max();
    int opt;
    while ((opt = getopt_long(argc, argv, "t:h", kLongOptions, nullptr)) != -1) {
        switch (opt) {
            case 't':
                if (!ParseTimeout(optarg, &timeout)) {
                    fprintf(stderr, "waitforprop: invalid timeout '%s'\n", optarg);
                    return kExitUsage;
                }
                break;
            case 'h':
                Usage(stdout);
                return EXIT_SUCCESS;
            default:
                Usage(stderr);
                return kExitUsage;
        }
    }

    int remaining = argc - optind;
    if (remaining < 1 || remaining > 2) {
        Usage(stderr);
        return kExitUsage;
    }

    const std::string key = argv[optind];
    bool matched;
    if (remaining == 2) {
        matched = android::base::WaitForProperty(key, argv[optind + 1], timeout);
    } else {
        matched = android::base::WaitForPropertyCreation(key, timeout);
    }

    if (!matched) {
        // Without a timeout, WaitForProperty only gives up when the property area
        // cannot be used (e.g. very early in boot, before init has set it up).
        const char* reason = timeout == std::chrono::milliseconds::max() ? "failed waiting"
                                                                          : "timed out waiting";
        if (remaining == 2) {
            fprintf(stderr, "waitforprop: %s for %s=%s\n", reason, key.c_str(), argv[optind + 1]);
        } else {
            fprintf(stderr, "waitforprop: %s for %s to be set\n", reason, key.c_str());
        }
        return kExitTimeout;
    }
    return EXIT_SUCCESS;
}
