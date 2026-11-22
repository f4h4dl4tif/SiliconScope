import CoreFoundation
import Darwin
import Foundation

/// Minimal dynamic binding to the private IOReport library (/usr/lib/libIOReport.dylib).
/// Loaded with dlopen so a missing symbol on a future macOS degrades to "no power data"
/// instead of a launch crash.
final class IOReportLibrary {
    typealias CopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias CreateSubscription = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias CreateSamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias ChannelGetString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias SimpleGetIntegerValue = @convention(c) (CFDictionary, Int32) -> Int64

    let copyChannelsInGroup: CopyChannelsInGroup
    let createSubscription: CreateSubscription
    let createSamples: CreateSamples
    let createSamplesDelta: CreateSamplesDelta
    let channelGetGroup: ChannelGetString
    let channelGetName: ChannelGetString
    let channelGetUnitLabel: ChannelGetString
    let simpleGetIntegerValue: SimpleGetIntegerValue

    static let shared: IOReportLibrary? = IOReportLibrary()

    private init?() {
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func load<T>(_ name: String, as: T.Type) -> T? {
            guard let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
        guard let a = load("IOReportCopyChannelsInGroup", as: CopyChannelsInGroup.self),
              let b = load("IOReportCreateSubscription", as: CreateSubscription.self),
              let c = load("IOReportCreateSamples", as: CreateSamples.self),
              let d = load("IOReportCreateSamplesDelta", as: CreateSamplesDelta.self),
              let e = load("IOReportChannelGetGroup", as: ChannelGetString.self),
              let f = load("IOReportChannelGetChannelName", as: ChannelGetString.self),
              let g = load("IOReportChannelGetUnitLabel", as: ChannelGetString.self),
              let h = load("IOReportSimpleGetIntegerValue", as: SimpleGetIntegerValue.self)
        else { return nil }
        copyChannelsInGroup = a; createSubscription = b; createSamples = c; createSamplesDelta = d
        channelGetGroup = e; channelGetName = f; channelGetUnitLabel = g; simpleGetIntegerValue = h
    }
}
