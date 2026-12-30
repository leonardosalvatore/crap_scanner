// Runs the SR18 helper inside the app, see sr18/bridge.h. Sr18.kt moves the bytes between the USB ports
// and the pipes that stand in for them here.
#include "bridge.h"

#include <jni.h>

#include <atomic>
#include <cerrno>
#include <cstdio>
#include <memory>
#include <poll.h>
#include <unistd.h>

namespace {

// One end of a pipe as the SDK wants its ports.
class PipePort : public sr18::ISerial {
public:
    PipePort(int fd, std::shared_ptr<std::atomic<bool>> gone) : fd_(fd), gone_(std::move(gone)) {}
    ~PipePort() override { close(); }
    int open(const std::string&, uint32_t) override { return isOpen() ? 0 : -ENODEV; }
    void close() override { if (fd_ >= 0) ::close(fd_); fd_ = -1; }
    int write(const uint8_t* buf, size_t n) override {
        const ssize_t w = ::write(fd_, buf, n);
        return w < 0 ? -errno : (int)w;
    }
    int read(uint8_t* buf, size_t n, int timeout_ms) override {
        pollfd p{fd_, POLLIN, 0};
        const int ready = ::poll(&p, 1, timeout_ms);
        if (ready == 0 || (ready < 0 && errno == EINTR)) return 0;
        const ssize_t r = ready < 0 ? -1 : ::read(fd_, buf, n);
        if (r > 0) return (int)r;
        *gone_ = true;  // the other end was closed, as the device is no longer there
        return -1;
    }
    bool isOpen() const override { return fd_ >= 0; }

private:
    int fd_;
    std::shared_ptr<std::atomic<bool>> gone_;
};

}  // namespace

extern "C" JNIEXPORT jint JNICALL Java_org_crapscanner_usb_Sr18_run(JNIEnv* env, jobject, jobjectArray args,
        jint in, jint out, jint rx, jint tx, jstring log) {
    const char* path = env->GetStringUTFChars(log, nullptr);
    if (std::freopen(path, "w", stderr)) std::setvbuf(stderr, nullptr, _IOLBF, 0);
    env->ReleaseStringUTFChars(log, path);

    std::vector<std::string> list;
    for (jsize i = 0; i < env->GetArrayLength(args); ++i) {
        auto s = (jstring)env->GetObjectArrayElement(args, i);
        const char* c = env->GetStringUTFChars(s, nullptr);
        list.emplace_back(c);
        env->ReleaseStringUTFChars(s, c);
        env->DeleteLocalRef(s);
    }
    auto gone = std::make_shared<std::atomic<bool>>(false);
    return run_bridge(list, in, out, rx < 0 ? nullptr : new PipePort(rx, gone),
        tx < 0 ? nullptr : new PipePort(tx, gone), [gone] { return !*gone; });
}
