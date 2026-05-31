;;; consult-location.el --- Select file locations with Consult -*- lexical-binding: t -*-

;; Copyright (c) 2026 Akinori Musha
;;
;; All rights reserved.
;;
;; Redistribution and use in source and binary forms, with or without
;; modification, are permitted provided that the following conditions
;; are met:
;; 1. Redistributions of source code must retain the above copyright
;;    notice, this list of conditions and the following disclaimer.
;; 2. Redistributions in binary form must reproduce the above copyright
;;    notice, this list of conditions and the following disclaimer in the
;;    documentation and/or other materials provided with the distribution.
;;
;; THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
;; ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
;; IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
;; ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
;; FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
;; DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
;; OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
;; HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
;; LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
;; OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
;; SUCH DAMAGE.

;; Author: Akinori Musha <knu@iDaemons.org>
;; URL: https://github.com/knu/consult-location.el
;; Created: 1 Jun 2026
;; Version: 0.0.1
;; Package-Requires: ((emacs "29.1") (consult "2.0"))
;; Keywords: convenience, files, matching

;;; Commentary:
;;
;; consult-location provides a command that scans the current buffer or
;; active region for file locations like:
;;
;;   path/to/file
;;   path/to/file:10
;;   path/to/file:10:2
;;   path/to/file:10 Message
;;   path/to/file:10:2: Message
;;
;; The locations are shown with Consult preview and jump support.  The
;; candidates use the `consult-location' completion category, so
;; embark-consult can export them.
;;
;; Use \\[consult-location] to browse locations.  With a prefix
;; argument, the command prompts for a base directory used to resolve
;; relative file names.  If a file is not found under that directory,
;; the current project root is also tried.

;;; Code:

(require 'cl-lib)
(require 'compile)
(require 'consult)
(require 'grep)
(require 'project)

(defgroup consult-location nil
  "Select file locations with Consult."
  :group 'consult)

(defcustom consult-location-try-project-root t
  "If non-nil, resolve relative paths against the current project root too."
  :type 'boolean
  :group 'consult-location)

(defconst consult-location--regexp
  "\\`\\(.+?\\):\\([0-9]+\\)\\(?::\\([0-9]+\\)\\)?\\([:[:space:]]\\|\\'\\).*\\'"
  "Regexp matching a file location line.")

(defun consult-location--file (file dir)
  "Return existing FILE resolved from DIR or project root."
  (let ((path (expand-file-name file dir)))
    (or (and (file-exists-p path) path)
        (when-let* (((not (file-name-absolute-p file)))
                    (consult-location-try-project-root)
                    (project (project-current))
                    (path (expand-file-name file (project-root project)))
                    ((file-exists-p path)))
          path))))

(defun consult-location--parse (line dir)
  "Parse LINE as a location relative to DIR.
Return (FILE LINE COLUMN FILE-END LINE-END COLUMN-END LOCATION-END), or nil."
  (let ((file (consult-location--file line dir)))
    (cond
     (file
      (list file 1 nil nil nil nil nil))
     ((string-match consult-location--regexp line)
      (setq file (consult-location--file (match-string 1 line) dir))
      (when file
        (list file
              (string-to-number (match-string 2 line))
              (when-let* ((column (match-string 3 line)))
                (string-to-number column))
              (match-end 1)
              (match-end 2)
              (match-end 3)
              (if (equal (match-string 4 line) ":")
                  (match-end 4)
                (or (match-end 3) (match-end 2)))))))))

(defun consult-location--fontify (line position)
  "Return fontified LINE for POSITION."
  (let ((line (copy-sequence line))
        (file-end (nth 3 position))
        (line-end (nth 4 position))
        (column-end (nth 5 position))
        (location-end (nth 6 position)))
    (when file-end
      (add-face-text-property 0 file-end grep-hit-face 'append line)
      (add-face-text-property 0 location-end compilation-message-face 'append line)
      (add-face-text-property (1+ file-end) line-end compilation-line-face 'append line)
      (when column-end
        (add-face-text-property (1+ line-end) column-end compilation-line-face 'append line)))
    line))

(defun consult-location--candidates (text dir)
  "Return Consult location candidates from TEXT relative to DIR."
  (cl-loop
   for line in (split-string text "\n" t "[[:space:]]+")
   for i from 0
   for position = (consult-location--parse line dir)
   when position
   collect (let ((candidate (concat (consult-location--fontify line position)
                                    (consult--tofu-encode i))))
             (add-text-properties
              0 1
              `(consult-location--position ,(list (nth 0 position)
                                                  (nth 1 position)
                                                  (nth 2 position)))
              candidate)
             candidate)))

(defun consult-location--position (candidate &optional find-file)
  "Return location marker for CANDIDATE.
FIND-FILE is the file open function, defaulting to `consult--file-action'."
  (when-let* ((candidate)
              (position (get-text-property 0 'consult-location--position candidate)))
    (consult--marker-from-line-column
     (funcall (or find-file #'consult--file-action) (nth 0 position))
     (nth 1 position)
     (1- (or (nth 2 position) 1)))))

(defun consult-location--state ()
  "Return Consult preview state for file locations."
  (let ((open (consult--temporary-files))
        (jump (consult--jump-state)))
    (lambda (action candidate)
      (unless candidate
        (funcall open))
      (funcall jump
               action
               (consult-location--position
                candidate
                (and (not (eq action 'return)) open))))))

;;;###autoload
(defun consult-location (beg end dir)
  "Select a file location from the active region or current buffer.
With prefix argument, prompt for DIR as the base directory."
  (interactive
   (append
    (if (use-region-p)
        (list (region-beginning) (region-end))
      (list (point-min) (point-max)))
    (list
     (if current-prefix-arg
         (read-directory-name "Base directory: " default-directory)
       default-directory))))
  (let ((candidates
         (consult-location--candidates
          (buffer-substring-no-properties beg end)
          dir)))
    (unless candidates
      (user-error "No file locations"))
    (consult--read
     candidates
     :prompt "File location: "
     :category 'consult-location
     :sort nil
     :require-match t
     :lookup #'consult--lookup-member
     :state (consult-location--state))))

(provide 'consult-location)

;;; consult-location.el ends here
