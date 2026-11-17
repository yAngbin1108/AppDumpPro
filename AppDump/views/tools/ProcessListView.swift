//
//  ProcessListView.swift
//  AppDump
//
//  进程管理：遍历内核 allproc/kernproc 链表列出全部进程，
//  可按名称过滤、可结束指定进程。
//
//  底层走 kexploit 的 proclist() / free_proclist() / killproc()。
//  proclist 会读内核内存，必须在后台线程调用。
//

import SwiftUI

struct ProcInfo: Identifiable {
    let id = UUID()
    let pid: UInt32
    let uid: UInt32
    let name: String
}

struct ProcessListView: View {
    @ObservedObject private var mgr = AppDumpMgr.shared

    @State private var procs: [ProcInfo] = []
    @State private var loading = false
    @State private var query = ""
    @State private var errormsg: String? = nil

    private var filtered: [ProcInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return procs }
        return procs.filter { $0.name.lowercased().contains(q) || String($0.pid) == q }
    }

    var body: some View {
        List {
            if let errormsg {
                Section {
                    PlainAlert(title: "错误", icon: "exclamationmark.triangle.fill",
                               text: errormsg, color: .red)
                }
            }

            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索进程名或 PID", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color.secondary.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if loading && procs.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在读取内核进程链表…").foregroundStyle(.secondary)
                    }
                }
            } else if filtered.isEmpty {
                Section {
                    Text(procs.isEmpty ? "未读到进程。" : "无匹配进程。")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(filtered) { p in
                        Button {
                            confirmKill(p)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("PID \(p.pid) · UID \(p.uid)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.red.opacity(0.75))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HeaderLabel(text: "进程 \(filtered.count)", icon: "list.bullet.rectangle")
                }
            }
        }
        .themedBackground()
        .navigationTitle("进程管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    load()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading)
            }
        }
        .onAppear {
            if procs.isEmpty { load() }
        }
    }

    // MARK: - 读取

    private func load() {
        guard mgr.dsready else {
            errormsg = "内核读写未就绪，请先运行漏洞利用。"
            return
        }
        errormsg = nil
        loading = true

        DispatchQueue.global(qos: .userInitiated).async {
            var count: Int32 = 0
            var items: [ProcInfo] = []

            let list = proclist(nil, &count)
            globallogger.log("(proc) proclist 返回 list=\(list != nil ? "非空" : "NULL") count=\(count)")

            if let list = list, count > 0 {
                items.reserveCapacity(Int(count))
                for i in 0..<Int(count) {
                    var e = list[i]
                    let name: String = withUnsafeBytes(of: &e.name) { raw in
                        guard let base = raw.baseAddress else { return "" }
                        return String(cString: base.assumingMemoryBound(to: CChar.self))
                    }
                    items.append(ProcInfo(pid: e.pid, uid: e.uid,
                                          name: name.isEmpty ? "(未知)" : name))
                }
                free_proclist(list)
            }

            items.sort { $0.name.lowercased() < $1.name.lowercased() }

            DispatchQueue.main.async {
                procs = items
                loading = false
                if items.isEmpty {
                    errormsg = "未能枚举进程（内核链表读取失败）。"
                }
            }
        }
    }

    // MARK: - 结束进程

    private func confirmKill(_ p: ProcInfo) {
        Alertinator.shared.alert(
            title: "结束进程？",
            body: "将向「\(p.name)」(PID \(p.pid)) 发送终止请求。系统关键进程可能导致注销或重启。",
            actionLabel: "结束",
            action: {
                let rc = killproc(pid_t(p.pid))
                AppDumpMgr.shared.logmsg("(proc) kill \(p.name) pid=\(p.pid) rc=\(rc)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    load()
                }
            }
        )
    }
}
