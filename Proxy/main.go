package main

import "C"
import (
 "bytes"
 "sync"
 "unsafe"
 "github.com/xtls/xray-core/core"
 _ "github.com/xtls/xray-core/main/distro/all"
)

// Both entry points are serialized by ManagedXray's MainActor.
var coreLock sync.Mutex
var active *core.Instance

//export SmotriXrayStart
func SmotriXrayStart(data unsafe.Pointer, length C.int) C.int {
 coreLock.Lock(); defer coreLock.Unlock()
 if active != nil || data == nil || length <= 0 { return 1 }
 cfg, err := core.LoadConfig("json", bytes.NewReader(C.GoBytes(data, length)))
 if err != nil { return 2 }
 instance, err := core.New(cfg)
 if err != nil { return 3 }
 if err = instance.Start(); err != nil {
  instance.Close()
  return 4
 }
 active = instance
 return 0
}

//export SmotriXrayStop
func SmotriXrayStop() {
 coreLock.Lock(); defer coreLock.Unlock()
 if active != nil {
  active.Close()
  active = nil
 }
}

func main() {}

