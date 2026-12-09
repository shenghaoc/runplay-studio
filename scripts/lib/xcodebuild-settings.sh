#!/usr/bin/env bash
# The build setting that every script passes to xcodebuild. Source this file;
# do not execute it directly.
#
# Xcode 26.6 builds the local package's targets with -suppress-warnings
# (SWIFT_SUPPRESS_WARNINGS=YES). This clashes with the -warnings-as-errors
# that Package.swift's .treatAllWarnings(as: .error) adds ("conflicting
# options '-warnings-as-errors' and '-suppress-warnings'"). Xcode 27.2 does
# not suppress them. Turning the suppression off lets both build. It lowers
# no warning level: our targets keep warnings as errors, and ZIPFoundation's
# warnings become visible. CI sets the same value as XCODEBUILD_PACKAGE_WARNINGS
# in .github/workflows/macos-verify.yml.
# shellcheck disable=SC2034 # sourced by the scripts that run xcodebuild
RUNPLAY_XCODEBUILD_PACKAGE_WARNINGS="SWIFT_SUPPRESS_WARNINGS=NO"
