#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-client.h>

#include "xdg-shell-client.h"

enum { WIDTH = 252, HEIGHT = 38, MENU_WIDTH = 420, MENU_HEIGHT = 470, MENU_SCALE = 2 };
enum { BAR_BYTES = WIDTH * HEIGHT * 4, FRAME_BYTES = BAR_BYTES + MENU_WIDTH * MENU_HEIGHT * MENU_SCALE * MENU_SCALE * 4 };

struct slot {
    struct wl_buffer *buffer;
    bool busy;
};

struct canvas {
    struct wl_surface *surface;
    struct slot slots[2];
    unsigned char *pixels;
    size_t bytes;
    int width, height, scale;
    bool configured;
    bool dirty;
    bool mapped;
};

struct panel {
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct xdg_wm_base *shell;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_surface *focus;
    struct xdg_surface *bar_role, *menu_role;
    struct xdg_popup *popup;
    struct canvas bar, menu;
    unsigned char latest[FRAME_BYTES];
    bool closed;
    bool frame_ready;
    int commands, x, y;
};

static void release_buffer(void *data, struct wl_buffer *buffer)
{
    (void)buffer;
    ((struct slot *)data)->busy = false;
}

static const struct wl_buffer_listener buffer_events = { .release = release_buffer };

static void draw(struct canvas *canvas, const unsigned char *frame, const char *name)
{
    if (!canvas->surface || !canvas->configured || !canvas->dirty)
        return;
    for (int i = 0; i < 2; i++) {
        struct slot *slot = &canvas->slots[i];
        if (slot->busy)
            continue;
        memcpy(canvas->pixels + i * canvas->bytes, frame, canvas->bytes);
        slot->busy = true;
        canvas->dirty = false;
        wl_surface_attach(canvas->surface, slot->buffer, 0, 0);
        wl_surface_damage(canvas->surface, 0, 0, canvas->width, canvas->height);
        wl_surface_commit(canvas->surface);
        if (!canvas->mapped) {
            fprintf(stderr, "Context Meter mapped %s in COSMIC\n", name);
            canvas->mapped = true;
        }
        break;
    }
}

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version)
{
    struct panel *panel = data;
    if (!strcmp(interface, wl_compositor_interface.name) && version >= 3)
        panel->compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 3);
    else if (!strcmp(interface, wl_shm_interface.name))
        panel->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    else if (!strcmp(interface, wl_seat_interface.name) && !panel->seat)
        panel->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    else if (!strcmp(interface, xdg_wm_base_interface.name))
        panel->shell = wl_registry_bind(registry, name, &xdg_wm_base_interface, 1);
}

static void registry_remove(void *data, struct wl_registry *registry, uint32_t name)
{
    (void)data;
    (void)registry;
    (void)name;
}

static void ping(void *data, struct xdg_wm_base *shell, uint32_t serial)
{
    (void)data;
    xdg_wm_base_pong(shell, serial);
}

static void configure_surface(void *data, struct xdg_surface *surface, uint32_t serial)
{
    struct canvas *canvas = data;
    xdg_surface_ack_configure(surface, serial);
    canvas->configured = true;
}

static void configure_toplevel(void *data, struct xdg_toplevel *toplevel, int32_t width,
                               int32_t height, struct wl_array *states)
{
    (void)data;
    (void)toplevel;
    (void)width;
    (void)height;
    (void)states;
}

static void close_toplevel(void *data, struct xdg_toplevel *toplevel)
{
    (void)toplevel;
    ((struct panel *)data)->closed = true;
}

static const struct wl_registry_listener registry_events = {
    .global = registry_global, .global_remove = registry_remove,
};
static const struct xdg_wm_base_listener shell_events = { .ping = ping };
static const struct xdg_surface_listener surface_events = { .configure = configure_surface };
static const struct xdg_toplevel_listener toplevel_events = {
    .configure = configure_toplevel, .close = close_toplevel,
};

static void close_menu(struct panel *panel)
{
    if (!panel->popup)
        return;
    if (panel->focus == panel->menu.surface)
        panel->focus = NULL;
    xdg_popup_destroy(panel->popup);
    xdg_surface_destroy(panel->menu_role);
    wl_surface_destroy(panel->menu.surface);
    panel->popup = NULL;
    panel->menu.surface = NULL;
    panel->menu.configured = false;
    panel->menu.mapped = false;
}

static void popup_configure(void *data, struct xdg_popup *popup, int32_t x, int32_t y,
                            int32_t width, int32_t height)
{
    (void)data; (void)popup; (void)x; (void)y; (void)width; (void)height;
}

static void popup_done(void *data, struct xdg_popup *popup)
{
    (void)popup;
    close_menu(data);
}

static const struct xdg_popup_listener popup_events = {
    .configure = popup_configure, .popup_done = popup_done,
};

static void open_menu(struct panel *panel)
{
    if (panel->popup || !panel->bar.mapped)
        return;
    struct xdg_positioner *position = xdg_wm_base_create_positioner(panel->shell);
    xdg_positioner_set_size(position, MENU_WIDTH, MENU_HEIGHT);
    xdg_positioner_set_anchor_rect(position, 0, 0, WIDTH, HEIGHT);
    xdg_positioner_set_anchor(position, XDG_POSITIONER_ANCHOR_BOTTOM);
    xdg_positioner_set_gravity(position, XDG_POSITIONER_GRAVITY_BOTTOM);
    xdg_positioner_set_constraint_adjustment(position, XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_X
                                            | XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y);
    panel->menu.surface = wl_compositor_create_surface(panel->compositor);
    wl_surface_set_buffer_scale(panel->menu.surface, panel->menu.scale);
    panel->menu_role = xdg_wm_base_get_xdg_surface(panel->shell, panel->menu.surface);
    xdg_surface_add_listener(panel->menu_role, &surface_events, &panel->menu);
    panel->popup = xdg_surface_get_popup(panel->menu_role, panel->bar_role, position);
    xdg_positioner_destroy(position);
    xdg_popup_add_listener(panel->popup, &popup_events, panel);
    panel->menu.dirty = panel->frame_ready;
    wl_surface_commit(panel->menu.surface);
}

static void pointer_motion(void *data, struct wl_pointer *pointer, uint32_t time,
                           wl_fixed_t x, wl_fixed_t y)
{
    (void)pointer; (void)time;
    struct panel *panel = data;
    panel->x = wl_fixed_to_int(x);
    panel->y = wl_fixed_to_int(y);
}

static void pointer_enter(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y)
{
    ((struct panel *)data)->focus = surface;
    pointer_motion(data, pointer, serial, x, y);
}

static void pointer_leave(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface)
{
    (void)pointer; (void)serial; (void)surface;
    ((struct panel *)data)->focus = NULL;
}

static void pointer_button(void *data, struct wl_pointer *pointer, uint32_t serial,
                           uint32_t time, uint32_t button, uint32_t state)
{
    (void)pointer; (void)time; (void)serial;
    struct panel *panel = data;
    if (button != BTN_LEFT || state != WL_POINTER_BUTTON_STATE_PRESSED)
        return;
    if (panel->focus == panel->bar.surface) {
        fprintf(stderr, "Context Meter received a status bar click\n");
        if (panel->popup)
            close_menu(panel);
        else
            open_menu(panel);
    } else if (panel->popup && panel->focus == panel->menu.surface) {
        char command[48];
        int length = snprintf(command, sizeof(command), "%d %d\n", panel->x, panel->y);
        if (length > 0 && (size_t)length < sizeof(command)) {
            ssize_t sent = write(panel->commands, command, (size_t)length);
            if (sent < 0 && errno == EPIPE)
                panel->closed = true;
        }
        /* Close the dropdown before bringing another window forward. */
        if ((panel->y >= 430 && (panel->x <= 135 || panel->x >= 350))
            || (panel->y < 53 && panel->x >= 325)
            || (panel->y >= 87 && panel->y < 281 && panel->x >= 272 && panel->x <= 396
                && (panel->y - 87) % 65 >= 29 && (panel->y - 87) % 65 <= 56))
            close_menu(panel);
    }
}

static void pointer_axis(void *data, struct wl_pointer *pointer, uint32_t time, uint32_t axis,
                         wl_fixed_t value)
{
    (void)data; (void)pointer; (void)time; (void)axis; (void)value;
}

static const struct wl_pointer_listener pointer_events = {
    .enter = pointer_enter, .leave = pointer_leave, .motion = pointer_motion,
    .button = pointer_button, .axis = pointer_axis,
};

static void seat_capabilities(void *data, struct wl_seat *seat, uint32_t capabilities)
{
    struct panel *panel = data;
    if ((capabilities & WL_SEAT_CAPABILITY_POINTER) && !panel->pointer) {
        fprintf(stderr, "Context Meter connected to the COSMIC pointer\n");
        panel->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(panel->pointer, &pointer_events, panel);
    } else if (!(capabilities & WL_SEAT_CAPABILITY_POINTER) && panel->pointer) {
        wl_pointer_destroy(panel->pointer);
        panel->pointer = NULL;
        panel->focus = NULL;
    }
}

static const struct wl_seat_listener seat_events = { .capabilities = seat_capabilities };

static bool create_buffers(struct wl_shm *shm, struct canvas *canvas)
{
    int fd = memfd_create("codex-context-meter", MFD_CLOEXEC);
    int width = canvas->width * canvas->scale;
    int height = canvas->height * canvas->scale;
    int stride = width * 4;
    canvas->bytes = (size_t)stride * height;
    if (fd < 0)
        return false;
    if (ftruncate(fd, 2 * canvas->bytes) < 0) {
        close(fd);
        return false;
    }
    canvas->pixels = mmap(NULL, 2 * canvas->bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (canvas->pixels == MAP_FAILED) {
        close(fd);
        return false;
    }
    struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, 2 * canvas->bytes);
    close(fd);
    for (int i = 0; i < 2; i++) {
        struct slot *slot = &canvas->slots[i];
        slot->buffer = wl_shm_pool_create_buffer(pool, i * canvas->bytes, width,
                                                 height, stride, WL_SHM_FORMAT_ARGB8888);
        wl_buffer_add_listener(slot->buffer, &buffer_events, slot);
    }
    wl_shm_pool_destroy(pool);
    return true;
}

static void run(struct panel *panel, struct wl_display *display, int input)
{
    unsigned char frame[FRAME_BYTES];
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    char *test_marker = NULL;
    bool test_popup = false;
    if (runtime && asprintf(&test_marker, "%s/codex-meter-test-popup", runtime) >= 0) {
        test_popup = unlink(test_marker) == 0;
        free(test_marker);
    }
    size_t received = 0;
    struct pollfd fds[] = {
        {.fd = wl_display_get_fd(display), .events = POLLIN},
        {.fd = input, .events = POLLIN},
    };
    while (!panel->closed) {
        draw(&panel->bar, panel->latest, "bar");
        if (test_popup && panel->bar.mapped) {
            open_menu(panel);
            test_popup = false;
        }
        draw(&panel->menu, panel->latest + BAR_BYTES, "dropdown");
        fds[0].events = POLLIN;
        if (wl_display_flush(display) < 0) {
            if (errno != EAGAIN)
                break;
            fds[0].events |= POLLOUT;
        }
        if (poll(fds, 2, -1) < 0) {
            if (errno == EINTR)
                continue;
            break;
        }
        if (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL))
            break;
        if ((fds[0].revents & POLLIN) && wl_display_dispatch(display) < 0)
            break;
        if (fds[1].revents & POLLIN) {
            ssize_t count = read(input, frame + received, FRAME_BYTES - received);
            if (count < 0 && errno == EINTR)
                continue;
            if (count <= 0)
                break;
            received += count;
            if (received == FRAME_BYTES) {
                memcpy(panel->latest, frame, FRAME_BYTES);
                panel->frame_ready = true;
                panel->bar.dirty = panel->menu.dirty = true;
                received = 0;
            }
        } else if (fds[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            break;
        }
    }
}

int main(int argc, char **argv)
{
    if (argc != 2 || !getenv("WAYLAND_SOCKET"))
        return 1;

    struct wl_display *display = wl_display_connect(NULL);
    if (!display)
        return 1;

    signal(SIGPIPE, SIG_IGN);
    struct panel panel = {
        .bar = {.width = WIDTH, .height = HEIGHT, .scale = 1},
        .menu = {.width = MENU_WIDTH, .height = MENU_HEIGHT, .scale = MENU_SCALE},
    };
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_events, &panel);
    if (wl_display_roundtrip(display) < 0 || !panel.compositor || !panel.shm || !panel.shell
        || !create_buffers(panel.shm, &panel.bar) || !create_buffers(panel.shm, &panel.menu))
        return 1;

    xdg_wm_base_add_listener(panel.shell, &shell_events, &panel);
    if (panel.seat)
        wl_seat_add_listener(panel.seat, &seat_events, &panel);
    panel.bar.surface = wl_compositor_create_surface(panel.compositor);
    panel.bar_role = xdg_wm_base_get_xdg_surface(panel.shell, panel.bar.surface);
    xdg_surface_add_listener(panel.bar_role, &surface_events, &panel.bar);
    struct xdg_toplevel *toplevel = xdg_surface_get_toplevel(panel.bar_role);
    xdg_toplevel_add_listener(toplevel, &toplevel_events, &panel);
    xdg_toplevel_set_app_id(toplevel, "io.github.owen31302.CodexContextMeter.Panel");
    xdg_toplevel_set_min_size(toplevel, WIDTH, HEIGHT);
    xdg_toplevel_set_max_size(toplevel, WIDTH, HEIGHT);
    wl_surface_commit(panel.bar.surface);

    int channel[2], commands[2];
    if (pipe2(channel, O_CLOEXEC) < 0 || pipe2(commands, O_CLOEXEC) < 0)
        return 1;
    pid_t parent = getpid();
    pid_t child = fork();
    if (child < 0)
        return 1;
    if (child == 0) {
        if (prctl(PR_SET_PDEATHSIG, SIGTERM) < 0 || getppid() != parent)
            _exit(126);
        close(wl_display_get_fd(display));
        if (dup2(channel[1], STDOUT_FILENO) < 0 || dup2(commands[0], STDIN_FILENO) < 0)
            _exit(126);
        execl("/usr/bin/python3", "python3", "-B", argv[1], (char *)NULL);
        _exit(127);
    }
    close(channel[1]);
    close(commands[0]);
    panel.commands = commands[1];
    if (fcntl(panel.commands, F_SETFL, O_NONBLOCK) < 0)
        return 1;
    run(&panel, display, channel[0]);
    close(channel[0]);
    close(panel.commands);
    kill(child, SIGTERM);
    while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
    munmap(panel.bar.pixels, 2 * panel.bar.bytes);
    munmap(panel.menu.pixels, 2 * panel.menu.bytes);
    wl_display_disconnect(display);
    return 0;
}
