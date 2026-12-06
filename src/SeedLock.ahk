; Making sure only one seeding run happens at a time, and starting and stopping one.
;
; A run holds a named mutex while it seeds. It also names its (hidden) main
; window "SynSeeder: seeding", so the setup window can find it and ask it to
; stop with a window message: the run then stops as if Ctrl+Alt+End was
; pressed, closing the game on its way out.

class SeedLock {
    static MUTEX := "Local\SynSeederSeeding"
    static TITLE := "SynSeeder: seeding"
    static handle := 0

    ; True if this process may seed; false if another run already is. Holds
    ; the lock until Release() or the process ends.
    static Claim() {
        h := DllCall("CreateMutexW", "Ptr", 0, "Int", false, "Str", SeedLock.MUTEX, "Ptr")
        if !h
            return false  ; e.g. a run started as administrator has it
        if A_LastError = 183 {  ; ERROR_ALREADY_EXISTS
            DllCall("CloseHandle", "Ptr", h)
            return false
        }
        SeedLock.handle := h
        return true
    }

    ; Lets go of the lock, so another process can take over the run.
    static Release() {
        if SeedLock.handle
            DllCall("CloseHandle", "Ptr", SeedLock.handle)
        SeedLock.handle := 0
    }

    ; True if a process holds the lock. Meaningful only while this one doesn't.
    static HeldElsewhere() {
        h := DllCall("OpenMutexW", "UInt", 0x00100000, "Int", false, "Str", SeedLock.MUTEX, "Ptr")  ; SYNCHRONIZE
        if !h
            return A_LastError = 5  ; access denied: it exists, held by a run started as administrator
        DllCall("CloseHandle", "Ptr", h)
        return true
    }

    ; The message that asks a run to stop.
    static StopMessage => DllCall("RegisterWindowMessageW", "Str", "SynSeederStopSeeding", "UInt")

    ; Marks this process as a seeding run and calls ``onStop`` when asked to stop.
    static Announce(onStop) {
        DllCall("SetWindowTextW", "Ptr", A_ScriptHwnd, "Str", SeedLock.TITLE)
        OnMessage(SeedLock.StopMessage, (*) => (onStop(), 0))
    }

    ; Main windows of the seeding runs, other than this process's own.
    static Runs() {
        out := []
        prev := DetectHiddenWindows(true)
        try {
            for hwnd in WinGetList(SeedLock.TITLE " ahk_class AutoHotkey")
                if hwnd != A_ScriptHwnd && WinGetTitle(hwnd) == SeedLock.TITLE
                    out.Push(hwnd)
        } finally {
            DetectHiddenWindows(prev)
        }
        return out
    }

    ; True once process ``pid`` has named its main window as a seeding run's,
    ; which a run does as soon as it has the lock (see RunSeed).
    static Announced(pid) {
        for hwnd in SeedLock.Runs()
            if SeedLock.Owner(hwnd) = pid
                return true
        return false
    }

    ; True while a run is going: one holds the lock, or is starting up or
    ; handing over to a new version and has its window up.
    static Running() => SeedLock.HeldElsewhere() || SeedLock.Runs().Length > 0

    ; Asks the run with main window ``hwnd`` to stop. Returns its process ID.
    static Ask(hwnd) {
        DllCall("PostMessageW", "Ptr", hwnd, "UInt", SeedLock.StopMessage, "Ptr", 0, "Ptr", 0)
        return SeedLock.Owner(hwnd)
    }

    ; The process ID of the program a window belongs to.
    static Owner(hwnd) {
        DllCall("GetWindowThreadProcessId", "Ptr", hwnd, "UInt*", &pid := 0)
        return pid
    }

    ; The process ID of a program named ``name``, or 0 (SeedLock's, so tests can swap it).
    static Find(name) => ProcessExist(name)

    ; Whether a process is still running, waiting up to ``seconds`` for one to
    ; end (true if it did), and ending one: SeedLock's, so tests can swap them.
    static Alive(pid) => ProcessExist(pid) != 0
    static WaitEnd(pid, seconds) => ProcessWaitClose(pid, seconds) = 0
    static End(pid) => ProcessClose(pid)

    ; Starts a program that keeps running after this one exits. Returns its process ID.
    static Spawn(program, arguments) {
        Run(QuoteArg(program) (arguments != "" ? " " arguments : ""), , , &pid)
        return pid
    }

    ; Starts a program whose exit code is wanted. Returns {pid, handle}, for
    ; ExitCode and then Forget (SeedLock's, so tests can swap them).
    static Watch(program, arguments) {
        pid := SeedLock.Spawn(program, arguments)
        ; SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION: to wait for it and read its exit code
        handle := DllCall("OpenProcess", "UInt", 0x00101000, "Int", false, "UInt", pid, "Ptr")
        if !handle {
            code := A_LastError
            try ProcessClose(pid)
            throw OSError(code)
        }
        return {pid: pid, handle: handle}
    }

    ; The exit code of a program started with Watch, or "" while it's running.
    static ExitCode(watched) {
        if DllCall("WaitForSingleObject", "Ptr", watched.handle, "UInt", 0, "UInt") != 0
            return ""  ; WAIT_TIMEOUT: still running
        if !DllCall("GetExitCodeProcess", "Ptr", watched.handle, "UInt*", &code := 0)
            throw OSError()
        return code
    }

    ; Done with a program started with Watch: ends it if it's still running.
    static Forget(watched) {
        try {
            if SeedLock.ExitCode(watched) == ""
                ProcessClose(watched.pid)
        }
        DllCall("CloseHandle", "Ptr", watched.handle)
    }
}
