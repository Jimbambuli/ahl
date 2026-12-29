// relocate_boot_image DIR: the device's boot image relocated by a random offset, as a runtime relocates it when it loads it
// (ASLR), written once into DIR/<isa> beside links to its oat and vdex files. Printed: the image location of the copy.
// A runtime started with -Ximage:LOCATION -Xnorelocate maps these files at their address, so that the processes of a world
// share their clean pages; the image must be uncompressed for that. The image checksums stay: the copy differs only by
// the offset.

#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "android-base/file.h"
#include "android-base/logging.h"
#include "android-base/stringprintf.h"
#include "android-base/strings.h"
#include "arch/instruction_set.h"
#include "base/array_ref.h"
#include "base/file_utils.h"
#include "base/locks.h"
#include "base/logging.h"
#include "base/mem_map.h"
#include "base/os.h"
#include "base/unix_file/fd_file.h"
#include "gc/space/image_space.h"
#include "oat/image.h"
#include "runtime.h"

namespace art {

// Only this thread, and no runtime: nothing else takes the mutator lock.
static bool RelocateBootImage(const std::string& dir) NO_THREAD_SAFETY_ANALYSIS {
  const char* bcp = getenv("BOOTCLASSPATH");
  if (bcp == nullptr) {
    LOG(ERROR) << "BOOTCLASSPATH is not set";
    return false;
  }
  std::vector<std::string> boot_class_path = android::base::Split(bcp, ":");
  std::string error_msg;
  // the device's own image, never an earlier copy in the ART APEX's data
  std::string location = GetDefaultBootImageLocationSafe(GetAndroidRoot(), /*deny_art_apex_data_files=*/true, &error_msg);
  if (location.empty()) {
    LOG(ERROR) << error_msg;
    return false;
  }
  std::vector<std::string> image_locations = android::base::Split(location, ":");
  // those the oat files were compiled with, as a runtime checks them
  std::string apex_versions = Runtime::GetApexVersions(ArrayRef<const std::string>(boot_class_path));
  std::vector<std::unique_ptr<gc::space::ImageSpace>> spaces;
  MemMap extra_reservation;
  if (!gc::space::ImageSpace::LoadBootImage(boot_class_path,
                                            boot_class_path,
                                            /*boot_class_path_files=*/{},
                                            /*boot_class_path_image_files=*/{},
                                            /*boot_class_path_vdex_files=*/{},
                                            /*boot_class_path_oat_files=*/{},
                                            image_locations,
                                            kRuntimeISA,
                                            /*relocate=*/true,
                                            /*executable=*/false,
                                            /*extra_reservation_size=*/0,
                                            /*allow_in_memory_compilation=*/false,
                                            apex_versions,
                                            &spaces,
                                            &extra_reservation)) {
    return false;
  }
  std::string isa_dir = dir + "/" + GetInstructionSetString(kRuntimeISA);
  if (mkdir(isa_dir.c_str(), 0755) != 0 && errno != EEXIST) {
    PLOG(ERROR) << "mkdir " << isa_dir;
    return false;
  }
  for (const std::unique_ptr<gc::space::ImageSpace>& space : spaces) {
    std::string source = space->GetImageFilename();
    // where the file has the image: behind a header of the whole file, at an offset of its own
    GlobalImageHeader file_header;
    ProcessMetadata metadata;
    std::unique_ptr<File> file(OS::OpenFileForReading(source.c_str()));
    if (file == nullptr) {
      PLOG(ERROR) << "open " << source;
      return false;
    }
    if (!gc::space::ImageSpace::ReadGlobalImageHeaderAndProcessMetadata(file.get(), &file_header, &metadata, &error_msg)) {
      LOG(ERROR) << error_msg;
      return false;
    }
    if (file_header.GetProcessCount() != 1u || metadata.HasCompressedBlock()) {
      LOG(ERROR) << source << " is compressed or has several images: its pages could not be shared";
      return false;
    }
    const size_t image_offset = metadata.GetImageOffset();
    const size_t image_size = space->GetImageHeader().GetImageSize();
    std::string content;
    if (!android::base::ReadFileToString(source, &content) || content.size() < image_offset + image_size) {
      PLOG(ERROR) << "read " << source;
      return false;
    }
    // the two headers and the image as relocated, the rest of the file (its bitmap and what tells where they are) as it is
    memcpy(content.data(), &space->GetGlobalImageHeader(), sizeof(GlobalImageHeader));
    memcpy(content.data() + image_offset, space->Begin(), image_size);
    std::string name = isa_dir + "/" + android::base::Basename(source);
    if (!android::base::WriteStringToFile(content, name)) {
      PLOG(ERROR) << "write " << name;
      return false;
    }
    for (const char* extension : {"oat", "vdex"}) {
      std::string link = ReplaceFileExtension(name, extension);
      unlink(link.c_str());
      if (symlink(ReplaceFileExtension(source, extension).c_str(), link.c_str()) != 0) {
        PLOG(ERROR) << "symlink " << link;
        return false;
      }
    }
  }
  std::vector<std::string> copies;
  for (const std::string& image_location : image_locations) {
    copies.push_back(dir + "/" + android::base::Basename(image_location.substr(0, image_location.find('!'))));
  }
  LOG(INFO) << android::base::StringPrintf("%s relocated to %p", location.c_str(), spaces.front()->Begin());
  printf("%s\n", android::base::Join(copies, ':').c_str());
  return true;
}

}  // namespace art

int main(int argc, char** argv) {
  art::Locks::Init();
  art::InitLogging(argv, art::Runtime::Abort);
  android::base::SetLogger(android::base::StderrLogger);  // into the log of the world's start
  art::MemMap::Init();
  setprogname("");  // the loader takes its process name from it, or else asks the runtime, which is not here
  if (argc != 2) {
    LOG(ERROR) << "usage: relocate_boot_image DIR";
    return 2;
  }
  return art::RelocateBootImage(argv[1]) ? 0 : 1;
}
