//
//  LoginView.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/19/26.
//

import SwiftUI
import Combine

struct LoginView: View {
    @StateObject private var viewModel = LoginViewModel(apiClient: .shared)
    
    var body: some View {
        // Not `NavigationView`: on the Mac that becomes a two-column split view and squeezed this
        // whole screen into the sidebar column.
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                
                VStack(spacing: 8) {
                    Text("Bluefin")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundColor(.blue)
                    
                    Text("Connect to your Jellyfin Server")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.bottom, 20)
                
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Server URL")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                        
                        TextField("http://jellyfin.example.com:8096", text: $viewModel.serverURLString)
                            .padding()
                            .background(Color.fieldBackground)
                            .cornerRadius(10)
                            .urlKeyboard()
                            .noAutocapitalization()
                            .disableAutocorrection(true)
                    }
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Username")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                        
                        Group {
                            #if os(macOS)
                            CredentialTextField(placeholder: "Jellyfin username", text: $viewModel.username, kind: .username)
                            #else
                            TextField("Jellyfin username", text: $viewModel.username)
                                .textContentType(.username)
                            #endif
                        }
                            .padding()
                            .background(Color.fieldBackground)
                            .cornerRadius(10)
                            .noAutocapitalization()
                            .disableAutocorrection(true)
                    }
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Password")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                        
                        Group {
                            #if os(macOS)
                            CredentialTextField(placeholder: "Required if set", text: $viewModel.passwordString, kind: .password)
                            #else
                            SecureField("Required if set", text: $viewModel.passwordString)
                                .textContentType(.password)
                            #endif
                        }
                            .padding()
                            .background(Color.fieldBackground)
                            .cornerRadius(10)
                            .noAutocapitalization()
                            .disableAutocorrection(true)
                    }
                }
                .padding(.horizontal, 24)
                
                if let error = viewModel.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                
                Spacer()
                
                Button(action: {
                    Task {
                        await viewModel.login()
                    }
                }) {
                    HStack {
                        if viewModel.isLoading {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .padding(.trailing, 8)
                        }
                        
                        Text(viewModel.isLoading ? "Connecting..." : "Log In")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }
                .disabled(viewModel.isLoading)
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
            .textFieldStyle(.plain)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .hidesNavigationBar()
        }
    }
}

struct LoginView_Previews: PreviewProvider {
    static var previews: some View {
        LoginView()
    }
}
