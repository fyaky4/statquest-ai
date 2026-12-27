BEGIN;

-- ============================================
-- MIGRATION 007a
-- STUDENT LEARNING PROGRESS SECURITY
-- ============================================

-- 1. CHECK ACCESS TO STUDENT PROGRESS

CREATE OR REPLACE FUNCTION public.can_view_student_progress(
    p_progress_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.student_content_progress sp
        JOIN public.class_enrollments ce
            ON ce.id = sp.enrollment_id
            AND ce.class_id = sp.class_id
        WHERE sp.id = p_progress_id
          AND (
              public.is_class_staff(sp.class_id)
              OR (
                  ce.student_id = auth.uid()
                  AND public.is_enrolled_student(
                      sp.class_id
                  )
              )
          )
    );
$$;

REVOKE ALL ON FUNCTION
    public.can_view_student_progress(uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.can_view_student_progress(uuid)
TO authenticated;


-- ============================================
-- 2. STUDENT CONTENT PROGRESS POLICY
-- ============================================

CREATE POLICY "Authorized users view student progress"
ON public.student_content_progress
FOR SELECT
TO authenticated
USING (
    public.can_view_student_progress(id)
);


-- ============================================
-- 3. ACTIVITY ATTEMPTS POLICY
-- ============================================

CREATE POLICY "Authorized users view activity attempts"
ON public.student_activity_attempts
FOR SELECT
TO authenticated
USING (
    public.can_view_student_progress(progress_id)
);


-- ============================================
-- 4. ACTIVITY SUBMISSIONS POLICY
-- ============================================

CREATE POLICY "Authorized users view activity submissions"
ON public.student_activity_submissions
FOR SELECT
TO authenticated
USING (
    public.can_view_student_progress(progress_id)
);


-- ============================================
-- 5. LEARNING EVENTS POLICY
-- ============================================

CREATE POLICY "Authorized users view learning events"
ON public.student_learning_events
FOR SELECT
TO authenticated
USING (
    public.can_view_student_progress(progress_id)
);


-- ============================================
-- 6. RESTRICT DIRECT CLIENT MODIFICATIONS
-- ============================================

REVOKE ALL ON TABLE
    public.student_content_progress,
    public.student_activity_attempts,
    public.student_activity_submissions,
    public.student_learning_events
FROM PUBLIC, anon, authenticated;


-- Allow authorized read access only.

GRANT SELECT ON TABLE
    public.student_content_progress,
    public.student_activity_attempts,
    public.student_activity_submissions,
    public.student_learning_events
TO authenticated;


-- ============================================
-- 7. AUTOMATIC TIMESTAMP UPDATES
-- ============================================

CREATE TRIGGER set_student_content_progress_updated_at
BEFORE UPDATE
ON public.student_content_progress
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();


CREATE TRIGGER set_activity_submissions_updated_at
BEFORE UPDATE
ON public.student_activity_submissions
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

COMMIT;