# Valve vendor scripts

This directory becomes `vendor/extra` of the AOSP tree. It holds the local manifests and the patches (`patches/base-patches-34`, applied by `apply-patches`) that make AOSP run in Lepton: some taken from the Waydroid, Halium and Hybris projects, the rest Lepton's own.
These changes trim out pieces of the AOSP build that are not necessary for Lepton, and also add necessary functionality, such as the process observer that notifies the outer world that the target app has closed.
