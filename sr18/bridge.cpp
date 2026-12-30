// Runs the Benewake SR18 and passes what it sees on to the Godot viewer, which starts this program.
//
//   sr18_bridge --rx PORT --tx PORT [--range M] [--voxel MM] [--flip 0|1] [--dirty 0|1] [--latest 0|1] [--fill 0|1]
//   sr18_bridge --sim FILE ...      no sensor: turns made from the ranges that tests/demo.gd wrote
//
// Frames go out on stdout, in the format of sketches/nova20_cloud/stream.h and protocol.gd. Lines
// come in on stdin: "c" forgets the cloud, "X" or the end of the input stops the sensor and quits,
// and "range", "voxel", "flip", "dirty", "latest" and "fill" change the options above. The SDK logs on stderr.
//
// The SDK is Benewake's own, from https://github.com/BenewakeTechnology/SR18. All this ever asks
// of the sensor is to start, to restart and to hand over its angle file: nothing that is stored.
#include "bridge.h"
#include "sr18_lidar_driver.h"
#include "turn.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <poll.h>
#include <random>
#include <string>
#include <sys/file.h>
#include <thread>
#include <unistd.h>

using Clock = std::chrono::steady_clock;
using std::chrono::milliseconds;

namespace {

constexpr uint8_t HELLO = 0x01, CLEAR = 0x04, FAR_POINTS = 0x05, STATE = 0x06, TEXT = 0x07, TURN = 0x08;
constexpr int UNIT_MM = 2;             // of the coordinates in FAR_POINTS: 16 bits then reach 65 m
constexpr int POINTS_PER_FRAME = 64;
constexpr size_t TURN_PART = 60000;    // bytes per frame of a turn; the length has 16 bits
constexpr float BLIND_M = 0.15f;       // the sensor cannot see closer than this
constexpr int PORT_WAIT_S = 40;        // ModemManager may try the ports for a while after plugging in
constexpr int FAULT_MS = 3000;         // faults are repeated every second for as long as they last
// The sensor starts counting its packets afresh, which the SDK takes for a loss in the first of its
// 10 s windows and reports during the second.
constexpr int COUNT_S = 25;
constexpr uint8_t DIRTY = 2;           // the SDK's worst level for the window

const auto started = Clock::now();
uint32_t now_ms() {
    return (uint32_t)std::chrono::duration_cast<milliseconds>(Clock::now() - started).count();
}

volatile std::sig_atomic_t asked_to_quit = 0;
void on_signal(int) { asked_to_quit = 1; }

struct Options {
    std::string rx, tx, sim;
    float range = 50;
    int voxel = 50;
    bool flip = false;   // mounted upside down
    bool dirty = true;   // also show what was seen through a dirty part of the window
    bool latest = true;  // each turn replaces the one before, rather than adding to the cloud
    bool fill = true;    // close small holes in a turn, where nothing came back
};

// ---- out: A5 5A | type | length u16 | payload | crc, little endian
int out_fd = -1;

struct Frame {
    std::string b;
    explicit Frame(uint8_t type) : b("\xA5\x5A") { u8(type); u16(0); }
    void u8(unsigned v) { b.push_back((char)v); }
    void u16(unsigned v) { u8(v & 0xFF); u8(v >> 8 & 0xFF); }
    void u32(uint32_t v) { u16(v & 0xFFFF); u16(v >> 16); }
    void send() {
        const size_t n = b.size() - 5;
        b[3] = (char)(n & 0xFF);
        b[4] = (char)(n >> 8);
        uint8_t crc = 0;
        // Checking the megabytes of whole turns would keep the viewer busy, and a pipe loses nothing.
        if ((uint8_t)b[2] != TURN) for (size_t i = 2; i < b.size(); ++i) crc ^= (uint8_t)b[i];
        u8(crc);
        for (size_t at = 0; at < b.size() && out_fd >= 0;) {
            const ssize_t w = write(out_fd, b.data() + at, b.size() - at);
            if (w > 0) at += (size_t)w;
            else if (errno != EINTR) { asked_to_quit = 1; return; }  // the viewer is gone
        }
    }
};

void say(bool error, const std::string& text) {
    std::fprintf(stderr, "[bridge] %s\n", text.c_str());
    Frame f(TEXT);
    f.u8(error);
    f.b += text;
    f.send();
}

// ---- in
class Commands {
public:
    explicit Commands(int fd) : fd_(fd) {}
    ~Commands() { shut(); }
    void shut() { if (fd_ >= 0) close(fd_); fd_ = -1; }
    // The complete lines that have arrived, waiting no longer than this for some
    std::vector<std::string> take(int wait_ms) {
        pollfd p{fd_, POLLIN, 0};
        if (open_ && poll(&p, 1, wait_ms) > 0) {
            char buf[512];
            const ssize_t n = read(fd_, buf, sizeof buf);
            if (n > 0) text_.append(buf, (size_t)n);
            else if (n == 0) open_ = false;
        }
        std::vector<std::string> lines;
        for (size_t end; (end = text_.find('\n')) != std::string::npos; text_.erase(0, end + 1))
            lines.push_back(text_.substr(0, end));
        if (!open_) lines.push_back("X");
        return lines;
    }
private:
    int fd_;
    std::string text_;
    bool open_ = true;
};

bool set_option(Options& o, const std::string& name, const std::string& value) {
    const double v = std::atof(value.c_str());
    if (name == "range" && v >= 1 && v <= 60) o.range = (float)v;
    else if (name == "voxel" && v >= 10 && v <= 400) o.voxel = (int)v;
    else if (name == "flip") o.flip = v != 0;
    else if (name == "dirty") o.dirty = v != 0;
    else if (name == "latest") o.latest = v != 0;
    else if (name == "fill") o.fill = v != 0;
    else return false;
    return true;
}

// ---- faults, which the SDK reports from a thread of its own
struct Faults {
    std::mutex mutex;
    unsigned code = 0, state = 0;
    Clock::time_point at{};
} faults;

void on_fault(const benewake::BW_FAULT_INFO& f, void*) {
    std::lock_guard<std::mutex> lock(faults.mutex);
    const bool old = Clock::now() - faults.at > milliseconds(FAULT_MS);
    // Several can last at once and take turns. Keep the worst: 2 is shut down, 1 a warning, and 3
    // merely standby.
    auto rank = [](unsigned s) { return s == 2 ? 3 : s == 1 ? 2 : s == 3 ? 1 : 0; };
    if (!old && f.fault_code != faults.code && rank(f.lidar_state) < rank(faults.state)) return;
    faults.code = f.fault_code;
    faults.state = f.lidar_state;
    faults.at = Clock::now();
}

// ---- the sensor
// Opens a port and keeps other copies of this program off it. The SDK opens it once more.
int hold_port(const std::string& path, std::string& why) {
    const int fd = open(path.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) { why = std::strerror(errno); return -errno; }
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) { close(fd); why = "still in use"; return -EBUSY; }
    return fd;
}

bool hold_ports(const Options& o, Commands& commands) {
    const auto until = Clock::now() + std::chrono::seconds(PORT_WAIT_S);
    bool told = false;
    for (;;) {
        std::string why;
        std::string which = o.rx;
        const int rx = hold_port(o.rx, why);
        int tx = -1;
        if (rx >= 0) { which = o.tx; tx = hold_port(o.tx, why); }
        if (rx >= 0 && tx >= 0) return true;  // held until the program ends
        if (rx >= 0) close(rx);
        const int err = rx < 0 ? rx : tx;
        if (err == -EACCES) {
            say(true, "No permission for " + which + ". Add yourself to the dialout group and log back in.");
            return false;
        }
        if (err != -EBUSY || Clock::now() > until) {
            say(true, which + ": " + why);
            return false;
        }
        if (!told) say(false, "Another program is using the port, waiting for it");
        told = true;
        for (auto& line : commands.take(500)) if (line == "X") return false;
        if (asked_to_quit) return false;
    }
}

// 2.1.7 leaves this out of start(). Without it the points would be a few degrees off.
bool read_angles(benewake::SR18Lidar& lidar) {
    uint8_t raw[72];
    for (int i = 0; i < 3; ++i) {
        if (lidar.readAngleFile(raw, 2000) != SR18_OK) continue;
        float v[CHANNELS], h[CHANNELS];
        benewake::decodeAngleFileDegrees(raw, v, h);
        // From about 40 degrees at the top to -8 at the bottom, or it is not an angle file
        bool sane = v[0] > 30 && v[0] < 50 && v[CHANNELS - 1] < 0 && v[CHANNELS - 1] > -20;
        for (int c = 1; c < CHANNELS; ++c) sane = sane && v[c] < v[c - 1] && std::fabs(h[c]) < 45;
        if (sane) return benewake::setDeviceChannelAnglesDegrees(v, h);
    }
    return false;
}

void send_hello(const Sieve& sieve) {
    Frame f(HELLO);
    f.u8(2);
    f.u8(CHANNELS);
    f.u16((unsigned)sieve.voxel_mm);
    f.u32(0);  // nothing is kept here
    f.u16(0);
    f.u16((unsigned)sieve.near_mm);
    f.u8((unsigned)sieve.levels);
    f.send();
}

void send_clear() {
    Frame f(CLEAR);
    f.u32(now_ms());
    f.send();
}

void send_points(const std::vector<Point>& points, uint32_t& first) {
    for (size_t at = 0; at < points.size(); at += POINTS_PER_FRAME) {
        const size_t n = std::min(points.size() - at, (size_t)POINTS_PER_FRAME);
        Frame f(FAR_POINTS);
        f.u32(now_ms());
        f.u32(first);
        f.u16((unsigned)n);
        f.u8(UNIT_MM);
        auto coord = [&](float m) {
            f.u16((uint16_t)(int16_t)std::clamp(std::lround(m * 1000 / UNIT_MM), -32767L, 32767L));
        };
        for (size_t i = at; i < at + n; ++i) {
            coord(points[i].p.x); coord(points[i].p.y); coord(points[i].p.z);
            f.u8(encodeNormal(points[i].n));
            f.u8(points[i].refl);
        }
        f.send();
        first += (uint32_t)n;
    }
}

// The layout is read by turn_of in protocol.gd.
void send_turn(const Picture& t) {
    std::string b;
    auto add = [&](const auto& v) { b.append((const char*)v.data(), v.size() * sizeof v[0]); };
    add(std::vector<uint32_t>{(uint32_t)t.range.size(), (uint32_t)t.triangles.size(), (uint32_t)t.lines.size()});
    add(std::vector<float>{t.nearest, t.furthest});
    add(t.pos); add(t.nrm); add(t.range); add(t.uv); add(t.uv2); add(t.instances);
    add(t.triangles); add(t.lines); add(t.refl);
    add(std::vector<uint32_t>{(uint32_t)t.down});
    const size_t parts = (b.size() + TURN_PART - 1) / TURN_PART;
    for (size_t i = 0; i < parts; ++i) {
        Frame f(TURN);
        f.u16((unsigned)i);
        f.u16((unsigned)parts);
        f.b.append(b, i * TURN_PART, TURN_PART);
        f.send();
    }
}

void send_state(benewake::SR18Lidar* lidar, bool angles, bool settled, int dirty_percent, unsigned hits) {
    uint16_t rpm = lidar ? 0 : 300;
    float lost = 0;
    if (lidar) {
        uint32_t delay;
        float frames_lost;
        lidar->getMotorSpeedRpm(rpm);
        lidar->getDataTransmissionState(delay, lost, frames_lost);
    }
    if (!settled) lost = 0;
    unsigned code = 0, state = 0;
    {
        std::lock_guard<std::mutex> lock(faults.mutex);
        if (Clock::now() - faults.at < milliseconds(FAULT_MS)) { code = faults.code; state = faults.state; }
    }
    Frame f(STATE);
    f.u32(now_ms());
    f.u16(rpm);
    f.u16((unsigned)std::clamp(std::lround(lost * 100), 0L, 10000L));
    f.u8((unsigned)dirty_percent);
    f.u8(angles);
    f.u32(hits);
    f.u8(state);
    f.u16(code);
    if (code) f.b += benewake::sr18_fault_code_name((uint16_t)code);
    f.send();
}

// Stands in for the sensor: the ranges of one turn in a scene that stands still, some noise, and a
// ball going round, to see that old points go.
class Simulation {
public:
    static constexpr int COLUMNS = 600;
    static constexpr float BALL_M = 0.35f, PATH_M = 2.6f, ROUND_S = 10;

    bool load(const std::string& path) {
        FILE* f = std::fopen(path.c_str(), "rb");
        if (!f) return false;
        ranges_.resize(CHANNELS * COLUMNS);
        const bool ok = std::fread(ranges_.data(), sizeof(float), ranges_.size(), f) == ranges_.size();
        std::fclose(f);
        return ok;
    }

    benewake::BwPointCloud::Ptr turn(const float v[CHANNELS], const float h[CHANNELS]) {
        next_ += milliseconds(200);
        std::this_thread::sleep_until(next_);
        const float a = now_ms() / 1000.0f * 6.2832f / ROUND_S;
        const Vec ball{PATH_M * std::sin(a), PATH_M * std::cos(a), 0.3f};
        auto cloud = std::make_shared<benewake::BwPointCloud>();
        for (int col = 0; col < COLUMNS; ++col) for (int ch = 0; ch < CHANNELS; ++ch) {
            const float az = (col * 360.0f / COLUMNS + h[ch]) * 0.0174533f, el = v[ch] * 0.0174533f;
            const Vec d{std::cos(el) * std::sin(az), std::cos(el) * std::cos(az), std::sin(el)};
            float r = ranges_[(size_t)ch * COLUMNS + col];
            const float along = d.dot(ball), off = ball.dot(ball) - along * along;
            if (along > 0 && off < BALL_M * BALL_M) r = std::min(r, along - std::sqrt(BALL_M * BALL_M - off));
            r += noise_(rng_);
            benewake::BwPoint p;
            p.channel = (uint8_t)ch;
            p.distance = r > BLIND_M && r < 60 ? (uint16_t)(r * 100) : 0;
            p.intensity = 120;
            p.x = d.x * r; p.y = d.y * r; p.z = d.z * r;
            cloud->points.push_back(p);
        }
        return cloud;
    }

private:
    std::vector<float> ranges_;
    std::mt19937 rng_{1};
    std::normal_distribution<float> noise_{0, 0.015f};
    Clock::time_point next_ = Clock::now();
};

int run(const std::vector<std::string>& args, Commands& commands, std::unique_ptr<sr18::ISerial> rx,
        std::unique_ptr<sr18::ISerial> tx, const std::function<bool()>& plugged) {
    Options o;
    for (size_t i = 0; i + 1 < args.size(); i += 2) {
        const std::string& name = args[i];
        if (name == "--rx") o.rx = args[i + 1];
        else if (name == "--tx") o.tx = args[i + 1];
        else if (name == "--sim") o.sim = args[i + 1];
        else if (name.rfind("--", 0) != 0 || !set_option(o, name.substr(2), args[i + 1])) {
            std::fprintf(stderr, "bad option %s %s\n", name.c_str(), args[i + 1].c_str());
            return 2;
        }
    }
    if (o.sim.empty() && !rx && (o.rx.empty() || o.tx.empty())) {
        std::fprintf(stderr, "usage: sr18_bridge --rx PORT --tx PORT, and options, see bridge.cpp\n");
        return 2;
    }

    Simulation simulation;
    std::unique_ptr<benewake::SR18Lidar> lidar;
    const auto begun = Clock::now();
    bool angles = true;
    if (!o.sim.empty()) {
        if (!simulation.load(o.sim)) {
            say(true, "Cannot read " + o.sim);
            return 1;
        }
    } else {
        if (rx) lidar = std::make_unique<benewake::SR18Lidar>(rx.release(), tx.release());
        else {
            if (!hold_ports(o, commands)) return 1;
            lidar = std::make_unique<benewake::SR18Lidar>(o.rx, o.tx);
        }
        lidar->registFaultCallback(on_fault, nullptr);
        say(false, "Starting the SR18");
        if (!lidar->start()) {
            say(true, "The SR18 does not answer. Check its power supply, and that the motor spins.");
            return 1;
        }
        angles = read_angles(*lidar);
    }
    if (!angles) say(false, "Could not read the sensor's angle file, using standard angles");

    float v[CHANNELS], h[CHANNELS];
    benewake::getChannelAnglesDegrees(v, h);
    Sieve sieve(o.voxel);
    Turn turn;
    uint32_t first = 0;
    int turns = 0, dirty_percent = 0, clouds = 0;
    unsigned hits = 0;
    auto last_turn = Clock::now(), last_state = Clock::time_point{};
    bool silent = false, quit = false;
    say(false, "");
    send_hello(sieve);

    while (!quit && !asked_to_quit) {
        for (auto& line : commands.take(0)) {
            const size_t space = line.find(' ');
            if (line == "X") quit = true;
            else if (line == "c") { sieve.forget(); first = 0; send_clear(); }
            else if (space != std::string::npos && set_option(o, line.substr(0, space), line.substr(space + 1))) {
                if (line.substr(0, space) == "fill") continue;  // the next turn is simply made that way
                sieve.reset(o.voxel);
                first = 0;
                send_clear();
                send_hello(sieve);
            }
        }
        if (quit) break;

        benewake::BwPointCloud::Ptr cloud;
        int id = 0;
        if (!lidar) cloud = simulation.turn(v, h);
        else if (!lidar->getData(cloud, id, 200)) cloud = nullptr;
        if (cloud) {
            last_turn = Clock::now();
            if (silent) say(false, "");
            silent = false;
            // The first turns are partial, or were made with the standard angles.
            const int columns = (int)cloud->points.size() / CHANNELS;
            if (++clouds > 2 && columns >= 100) {
                if (columns != turn.columns) turn.setAngles(h, columns);
                turn.columns = columns;
                turn.samples.assign((size_t)columns * CHANNELS, {});
                int seen_dirty = 0;
                hits = 0;
                for (size_t i = 0; i < (size_t)columns * CHANNELS; ++i) {
                    const auto& p = cloud->points[i];
                    if (p.distance == 0 || p.channel >= CHANNELS) continue;
                    ++hits;
                    const bool dirty = p.contamination == DIRTY;
                    seen_dirty += dirty;
                    Sample& s = turn.samples[(size_t)p.channel * columns + i / CHANNELS];
                    s.p = o.flip ? Vec{-p.x, p.y, -p.z} : Vec{p.x, p.y, p.z};
                    s.refl = p.intensity;
                    const float r = s.p.len();
                    s.ok = r > BLIND_M + 0.01f && r <= o.range && (o.dirty || !dirty);
                    s.beyond = r > o.range;
                }
                dirty_percent = hits ? (int)std::lround(100.0 * seen_dirty / hits) : 0;
                turn.drop_strays();
                if (o.latest) {
                    if (o.fill) turn.fill_holes();
                    send_turn(Picture(turn));
                } else send_points(sieve.take(turn), first);
                ++turns;
            }
        }
        if (Clock::now() - last_turn > std::chrono::seconds(3)) {
            hits = 0;
            if (plugged ? !plugged() : access(o.rx.c_str(), F_OK) != 0) {
                // Without its port the SDK can only wait, so leave without saying goodbye.
                say(true, "The SR18's adapter was unplugged");
                if (!plugged) _exit(1);
                return 1;
            }
            if (!silent) say(false, "The SR18 sends nothing. Check its power supply, and that the motor spins.");
            silent = true;
        }
        if (Clock::now() - last_state > milliseconds(500)) {
            last_state = Clock::now();
            send_state(lidar.get(), angles, Clock::now() - begun > std::chrono::seconds(COUNT_S), dirty_percent, hits);
        }
    }
    // The viewer need not wait for the sensor to stop.
    close(out_fd);
    out_fd = -1;
    commands.shut();
    if (lidar) lidar->stop();
    std::fprintf(stderr, "[bridge] stopped after %d turns\n", turns);
    return 0;
}

}  // namespace

int run_bridge(const std::vector<std::string>& args, int in, int out, sr18::ISerial* rx, sr18::ISerial* tx,
               const std::function<bool()>& plugged) {
    out_fd = out;
    asked_to_quit = 0;
    {
        std::lock_guard<std::mutex> lock(faults.mutex);
        faults.at = {};
    }
    Commands commands(in);
    const int result = run(args, commands, std::unique_ptr<sr18::ISerial>(rx), std::unique_ptr<sr18::ISerial>(tx), plugged);
    if (out_fd >= 0) close(out_fd);
    out_fd = -1;
    return result;
}

#ifndef SR18_LIBRARY
int main(int argc, char** argv) {
    // The SDK must never write among the frames, so they get stdout's place to themselves.
    const int out = dup(1);
    dup2(2, 1);
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGTERM, on_signal);
    std::signal(SIGINT, on_signal);
    return run_bridge(std::vector<std::string>(argv + 1, argv + argc), 0, out, nullptr, nullptr, nullptr);
}
#endif
