import SwiftUI

/// Settings → Weather, natively (SettingsDialog::buildWeatherTab). Every value is a "wx/"
/// QSettings key; the bridge asks the weather service to re-read its config after each write.
struct WeatherSettingsPane: View {
    @Bindable var store: SettingsStore
    /// Off where the unit is chosen with the station's details.
    var showsUnit = true

    private static let kmPerMile = 1.60934

    private var disclaimer: Bool { store.page("qs:wx/disclaimer_accepted", .bool(false)).boolValue ?? false }
    private var useKm: Bool { store.page("qs:wx/distance_unit", .string("mi")).stringValue == "km" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("Weather alerts") {
                SettingsCheck("I understand these alerts are advisory only and not a substitute for official warnings.",
                              isOn: Binding(
                                get: { disclaimer },
                                set: { on in
                                    store.setPage("qs:wx/disclaimer_accepted", .bool(on))
                                    if !on { store.setPage("qs:wx/enabled", .bool(false)) }
                                }))
                SettingsCheck("Enable weather alerts", isOn: store.pageBool("qs:wx/enabled", false))
                    .disabled(!disclaimer)
            }
            SettingsColumns {
                VStack(spacing: 14) { sources; notifications }
                VStack(spacing: 14) { thresholds; credentials }
            }
        }
    }

    private var sources: some View {
        SettingsCard("Sources") {
            SettingsCheck("Blitzortung: global lightning (free, no key)", isOn: store.pageBool("qs:wx/src_blitzortung", true))
            SettingsCheck("NWS / weather.gov: wind and severe alerts (free)", isOn: store.pageBool("qs:wx/src_nws", true))
            SettingsCheck("NWS METAR: live wind from a station (free)", isOn: store.pageBool("qs:wx/src_nws_metar", true))
            SettingsCheck("Ambient Weather: your station (needs keys)", isOn: store.pageBool("qs:wx/src_ambient", false))
            SettingsCheck("Ecowitt: your station (needs keys)", isOn: store.pageBool("qs:wx/src_ecowitt", false))
        }
    }

    private var notifications: some View {
        SettingsCard("Notifications") {
            SettingsCheck("Desktop notification on alert", isOn: store.pageBool("qs:wx/desktop_enabled", true))
            SettingsCheck("Audible chime on alert", isOn: store.pageBool("qs:wx/audio_enabled", true))
            SettingsCheck("Pop NWS High/Extreme Wind Warnings", isOn: store.pageBool("qs:wx/nws_wind_toast", false))
                .help("When on, an active NWS High/Extreme Wind Warning for your location pops a wind toast even if your local readings are below the thresholds. The header badge reflects the NWS warning either way.")
            Button("Send test alert") { store.perform("wx.test") }
                .buttonStyle(ConsoleChipButtonStyle(.on))
                .help("Light the header badges and fire one toast for a few seconds.")
        }
    }

    private var thresholds: some View {
        SettingsCard("Thresholds") {
            SettingsRow("Lightning range") {
                // Stored in km; shown in the chosen unit.
                SettingsNumberField("Lightning range", value: Binding(
                    get: {
                        let km = store.page("qs:wx/lightning_range_km", .double(80)).doubleValue ?? 80
                        return (useKm ? km : km / Self.kmPerMile).rounded()
                    },
                    set: { store.setPage("qs:wx/lightning_range_km", .double(useKm ? $0 : $0 * Self.kmPerMile)) }),
                    range: 3...600, suffix: useKm ? "km" : "mi")
            }
            SettingsRow("Wind sustained ≥") {
                SettingsNumberField("Wind sustained", value: wholeDouble("qs:wx/wind_sustained_mph", 30),
                                    range: 5...100, suffix: "mph")
            }
            SettingsRow("Wind gust ≥") {
                SettingsNumberField("Wind gust", value: wholeDouble("qs:wx/wind_gust_mph", 40),
                                    range: 10...150, suffix: "mph")
            }
            SettingsRow("METAR station") {
                SettingsTextField("METAR station", text: store.pageString("qs:wx/nws_metar_station", ""),
                                  placeholder: "ICAO, e.g. KTOL", width: 140,
                                  transform: { $0.trimmingCharacters(in: .whitespaces).uppercased() })
            }
            if showsUnit { SettingsRow("Distance unit") {
                LyraSegmentedControl("Distance unit", selection: store.pageString("qs:wx/distance_unit", "mi"),
                                     options: ["mi", "km"], title: { $0 == "km" ? "Kilometres" : "Miles" },
                                     accent: LyraDS.Palette.cyan)
            } }
        }
    }

    /// A double QSettings value shown as whole numbers (the classic spin boxes).
    private func wholeDouble(_ key: String, _ fallback: Double) -> Binding<Double> {
        Binding(get: { (store.page(key, .double(fallback)).doubleValue ?? fallback).rounded() },
                set: { store.setPage(key, .double($0)) })
    }

    private var credentials: some View {
        SettingsCard("Station API credentials") {
            SettingsRow("Ambient API key") {
                SettingsTextField("Ambient API key", text: store.pageString("qs:wx/ambient_api_key", ""), secure: true)
            }
            SettingsRow("Ambient Application key") {
                SettingsTextField("Ambient Application key", text: store.pageString("qs:wx/ambient_app_key", ""), secure: true)
            }
            SettingsRow("Ecowitt Application key") {
                SettingsTextField("Ecowitt Application key", text: store.pageString("qs:wx/ecowitt_app_key", ""), secure: true)
            }
            SettingsRow("Ecowitt API key") {
                SettingsTextField("Ecowitt API key", text: store.pageString("qs:wx/ecowitt_api_key", ""), secure: true)
            }
            SettingsRow("Ecowitt gateway MAC") {
                SettingsTextField("Ecowitt gateway MAC", text: store.pageString("qs:wx/ecowitt_mac", ""),
                                  placeholder: "e.g. 34:94:54:AB:CD:EF", width: 180,
                                  transform: { $0.trimmingCharacters(in: .whitespaces).uppercased() })
            }
        }
    }
}

#Preview("Weather") {
    WeatherSettingsPane(store: SettingsStore(backend: MockSettingsBackend()))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
