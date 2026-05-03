const std = @import("std");
const clap = @import("clap");

const Io = std.Io;

const OutputFormat = enum { json, csv, summary };

const Issue = struct {
    id: i64,
    iid: i64,
    project_id: i64,
    title: []const u8,
    state: []const u8,
    created_at: []const u8,
    updated_at: []const u8,
    web_url: []const u8,
    description: ?[]const u8 = null,
    labels: []const []const u8 = &.{},
    author: User = .{ .username = "" },
};

const User = struct {
    username: []const u8,
};

fn fetchUrl(
    gpa: std.mem.Allocator,
    client: *std.http.Client,
    url: []const u8,
    token: []const u8,
) ![]u8 {
    var response_aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer response_aw.deinit();

    const result = try client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &response_aw.writer,
        .extra_headers = &.{
            .{ .name = "PRIVATE-TOKEN", .value = token },
        },
    });

    if (@intFromEnum(result.status) >= 400) {
        const body = try response_aw.toOwnedSlice();
        defer gpa.free(body);
        std.debug.print("HTTP {d}: {s}\n", .{ @intFromEnum(result.status), body });
        return error.HttpError;
    }

    return response_aw.toOwnedSlice();
}

fn getCurrentUsername(
    gpa: std.mem.Allocator,
    client: *std.http.Client,
    base_url: []const u8,
    token: []const u8,
) ![]u8 {
    const url = try std.fmt.allocPrint(gpa, "{s}/api/v4/user", .{base_url});
    defer gpa.free(url);

    const body = try fetchUrl(gpa, client, url, token);
    defer gpa.free(body);

    const parsed = try std.json.parseFromSlice(User, gpa, body, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    return gpa.dupe(u8, parsed.value.username);
}

fn formatIso8601(timestamp: i64, buf: []u8) ![]u8 {
    const secs: u64 = @intCast(@max(0, timestamp));
    const epoch_seconds = std.time.epoch.EpochSeconds{ .secs = secs };
    const epoch_day = epoch_seconds.getEpochDay();
    const year_day = epoch_day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch_seconds.getDaySeconds();

    return std.fmt.bufPrint(buf, "{d:04}-{d:02}-{d:02}T{d:02}:{d:02}:{d:02}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
    });
}

fn fetchAllIssues(
    gpa: std.mem.Allocator,
    io: Io,
    client: *std.http.Client,
    base_url: []const u8,
    token: []const u8,
    username: []const u8,
    all: bool,
    days: ?usize,
) ![]Issue {
    var issues: std.ArrayList(Issue) = .empty;
    errdefer {
        for (issues.items) |issue| freeIssue(gpa, issue);
        issues.deinit(gpa);
    }

    const scope = if (all) "all" else "assigned_to_me";

    var date_buf: [32]u8 = undefined;
    var updated_after: ?[]const u8 = null;
    if (days) |d| {
        const now_secs = Io.Timestamp.now(io, .real).toSeconds();
        const from = now_secs - @as(i64, @intCast(d)) * 86400;
        updated_after = try formatIso8601(from, &date_buf);
    }

    var page: usize = 1;
    const per_page: usize = 100;

    while (true) {
        const assignee_param: []const u8 = if (all)
            ""
        else
            try std.fmt.allocPrint(gpa, "&assignee_username={s}", .{username});
        defer if (!all) gpa.free(assignee_param);

        const url = if (updated_after) |ua|
            try std.fmt.allocPrint(gpa, "{s}/api/v4/issues?scope={s}{s}&per_page={d}&page={d}&updated_after={s}", .{ base_url, scope, assignee_param, per_page, page, ua })
        else
            try std.fmt.allocPrint(gpa, "{s}/api/v4/issues?scope={s}{s}&per_page={d}&page={d}", .{ base_url, scope, assignee_param, per_page, page });
        defer gpa.free(url);

        const body = try fetchUrl(gpa, client, url, token);
        defer gpa.free(body);

        const parsed = try std.json.parseFromSlice([]Issue, gpa, body, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();

        const count = parsed.value.len;
        for (parsed.value) |issue| {
            const labels = try gpa.alloc([]const u8, issue.labels.len);
            for (issue.labels, 0..) |l, i| labels[i] = try gpa.dupe(u8, l);

            try issues.append(gpa, .{
                .id = issue.id,
                .iid = issue.iid,
                .project_id = issue.project_id,
                .title = try gpa.dupe(u8, issue.title),
                .state = try gpa.dupe(u8, issue.state),
                .created_at = try gpa.dupe(u8, issue.created_at),
                .updated_at = try gpa.dupe(u8, issue.updated_at),
                .web_url = try gpa.dupe(u8, issue.web_url),
                .description = if (issue.description) |d| try gpa.dupe(u8, d) else null,
                .labels = labels,
                .author = .{ .username = try gpa.dupe(u8, issue.author.username) },
            });
        }

        if (count < per_page) break;
        page += 1;
    }

    return issues.toOwnedSlice(gpa);
}

fn freeIssue(gpa: std.mem.Allocator, issue: Issue) void {
    gpa.free(issue.title);
    gpa.free(issue.state);
    gpa.free(issue.created_at);
    gpa.free(issue.updated_at);
    gpa.free(issue.web_url);
    if (issue.description) |d| gpa.free(d);
    for (issue.labels) |l| gpa.free(l);
    gpa.free(issue.labels);
    gpa.free(issue.author.username);
}

fn hasLabel(issue: Issue, label: []const u8) bool {
    for (issue.labels) |l| {
        if (std.mem.eql(u8, l, label)) return true;
    }
    return false;
}

fn outputJson(w: *Io.Writer, issues: []const Issue) !void {
    try std.json.Stringify.value(issues, .{ .whitespace = .indent_2 }, w);
    try w.writeByte('\n');
}

fn outputSummary(w: *Io.Writer, issues: []const Issue, show_user: bool) !void {
    const Group = struct {
        name: []const u8,
        label: []const u8,
        include_closed: bool,
    };
    const groups = [_]Group{
        .{ .name = "New", .label = "Status::New", .include_closed = false },
        .{ .name = "In Progress", .label = "Status::In Progress", .include_closed = false },
        .{ .name = "Impediments", .label = "Status::Impediments", .include_closed = false },
        .{ .name = "Resolved", .label = "Status::Resolved", .include_closed = true },
    };

    for (groups) |g| {
        var count: usize = 0;
        for (issues) |issue| {
            const closed = std.mem.eql(u8, issue.state, "closed");
            const matches = if (g.include_closed)
                closed or hasLabel(issue, g.label)
            else
                !closed and hasLabel(issue, g.label);
            if (matches) count += 1;
        }

        try w.print("{s}({d})\n", .{ g.name, count });
        for (0..g.name.len) |_| try w.writeByte('-');
        try w.writeByte('\n');

        for (issues) |issue| {
            const closed = std.mem.eql(u8, issue.state, "closed");
            const matches = if (g.include_closed)
                closed or hasLabel(issue, g.label)
            else
                !closed and hasLabel(issue, g.label);
            if (!matches) continue;

            const date = if (issue.updated_at.len >= 10) issue.updated_at[0..10] else issue.updated_at;
            if (show_user) {
                try w.print("  {s}  {s}  (@{s})\n", .{ date, issue.title, issue.author.username });
            } else {
                try w.print("  {s}  {s}\n", .{ date, issue.title });
            }
        }
        if (count == 0) try w.writeAll("  (none)\n");
        try w.writeByte('\n');
    }
}

fn outputCsv(w: *Io.Writer, issues: []const Issue) !void {
    try w.writeAll("id,iid,project_id,title,state,created_at,updated_at,web_url\n");
    for (issues) |issue| {
        try w.print("{d},{d},{d},\"", .{ issue.id, issue.iid, issue.project_id });
        for (issue.title) |ch| {
            if (ch == '"') try w.writeByte('"');
            try w.writeByte(ch);
        }
        try w.print("\",{s},{s},{s},{s}\n", .{
            issue.state,
            issue.created_at,
            issue.updated_at,
            issue.web_url,
        });
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    const params = comptime clap.parseParamsComptime(
        \\-h, --help              Display help and exit.
        \\-d, --days <usize>      Fetch issues updated within last N days.
        \\-u, --username <str>    Username to filter issues (default: current user).
        \\-a, --all               Fetch all issues, not just assigned to username.
        \\-p, --print             Print output to stdout (default behavior).
        \\-o, --output <str>      Output format: json (default), csv, or summary.
        \\    --token <str>       GitLab API token (or GITLAB_TOKEN env var).
        \\    --url <str>         GitLab base URL (or GITLAB_URL env var).
        \\
    );

    var diag = clap.Diagnostic{};
    var res = clap.parse(clap.Help, &params, clap.parsers.default, init.minimal.args, .{
        .allocator = gpa,
        .diagnostic = &diag,
    }) catch |err| {
        var stderr_buf: [256]u8 = undefined;
        var stderr = Io.File.stderr().writer(io, &stderr_buf);
        diag.report(&stderr.interface, err) catch {};
        try stderr.interface.flush();
        return err;
    };
    defer res.deinit();

    if (res.args.help != 0) {
        var stderr_buf: [256]u8 = undefined;
        var stderr = Io.File.stderr().writer(io, &stderr_buf);
        try clap.help(&stderr.interface, clap.Help, &params, .{});
        try stderr.interface.flush();
        return;
    }

    // Resolve token
    const token: []const u8 = if (res.args.token) |t|
        t
    else if (init.environ_map.get("GITLAB_TOKEN")) |t|
        t
    else {
        std.debug.print("error: no GitLab token (use --token or set GITLAB_TOKEN)\n", .{});
        return error.MissingToken;
    };

    // Resolve base URL
    const base_url: []const u8 = if (res.args.url) |u|
        u
    else if (init.environ_map.get("GITLAB_URL")) |u|
        u
    else
        "https://gitlab.com";

    // Resolve output format
    const fmt_str = res.args.output orelse "json";
    const output_format: OutputFormat = if (std.mem.eql(u8, fmt_str, "csv"))
        .csv
    else if (std.mem.eql(u8, fmt_str, "json"))
        .json
    else if (std.mem.eql(u8, fmt_str, "summary"))
        .summary
    else {
        std.debug.print("error: unknown output format '{s}' (use json, csv, or summary)\n", .{fmt_str});
        return error.InvalidOutputFormat;
    };

    var client = std.http.Client{ .allocator = gpa, .io = io };
    defer client.deinit();

    // Resolve username
    var username_allocated = false;
    const username: []const u8 = if (res.args.username) |u|
        u
    else if (init.environ_map.get("GITLAB_USERNAME")) |u|
        u
    else blk: {
        std.debug.print("Fetching current user...\n", .{});
        const u = try getCurrentUsername(gpa, &client, base_url, token);
        username_allocated = true;
        break :blk u;
    };
    defer if (username_allocated) gpa.free(username);

    std.debug.print("Fetching issues for '{s}'...\n", .{username});

    const issues = try fetchAllIssues(
        gpa,
        io,
        &client,
        base_url,
        token,
        username,
        res.args.all != 0,
        res.args.days,
    );
    defer {
        for (issues) |issue| freeIssue(gpa, issue);
        gpa.free(issues);
    }

    std.debug.print("Found {d} issue(s).\n", .{issues.len});

    var stdout_buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &stdout_buf);
    switch (output_format) {
        .json => try outputJson(&stdout.interface, issues),
        .csv => try outputCsv(&stdout.interface, issues),
        .summary => try outputSummary(&stdout.interface, issues, res.args.all != 0),
    }
    try stdout.interface.flush();
}
