-- Apple and Google sign-up carry no role in the user metadata, so
-- handle_new_user stored a null default_role and the access token had no
-- user_role claim. Default to client; only that expression changes.
-- Re-runnable.

CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$BEGIN

  -- 1. Create the user (identity layer only)

  INSERT INTO public.users (
    id,
    email,
    phone,
    default_role
  )
  VALUES (
    NEW.id,
    NEW.email,
    NEW.raw_user_meta_data->>'phone',
    COALESCE(
      (NEW.raw_user_meta_data->>'role')::public.role_type,
      'client'::public.role_type
    )
  );

  -- 2. Create the client profile
  INSERT INTO public.profiles (
    user_id,
    role,
    first_name,
    last_name,
    status
  )
  VALUES (
    NEW.id,
    'client'::public.role_type,
    COALESCE(
      NEW.raw_user_meta_data->>'first_name',
      split_part(NEW.raw_user_meta_data->>'full_name', ' ', 1),
      split_part(NEW.email, '@', 1)
    ),
    COALESCE(
      NEW.raw_user_meta_data->>'last_name',
      NULLIF(split_part(NEW.raw_user_meta_data->>'full_name', ' ', 2), '')
    ),
    'active'
  );

  -- 3. Create the scout profile
  INSERT INTO public.profiles (
    user_id,
    role,
    first_name,
    last_name,
    status
  )
  VALUES (
    NEW.id,
    'scout'::public.role_type,
    COALESCE(
      NEW.raw_user_meta_data->>'first_name',
      split_part(NEW.raw_user_meta_data->>'full_name', ' ', 1),
      split_part(NEW.email, '@', 1)
    ),
    COALESCE(
      NEW.raw_user_meta_data->>'last_name',
      NULLIF(split_part(NEW.raw_user_meta_data->>'full_name', ' ', 2), '')
    ),
    'inactive'
  );

  RETURN NEW;
END;$function$
;

update public.users
set default_role = 'client'
where default_role is null;
